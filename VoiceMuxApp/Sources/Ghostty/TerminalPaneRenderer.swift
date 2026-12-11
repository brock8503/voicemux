import Foundation
import GhosttyKit
import QuartzCore
import UIKit

/// A backend's reference to one native terminal. The pane renderer holds it
/// until its native surface over that terminal is freed.
protocol RetainedGhosttyTerminal: AnyObject {
    var handle: ghostty_terminal_t { get }
}

/// The backend's native lifetime fence for a pane renderer. Registration
/// admits the renderer to the backend's terminal-change notifications. The
/// unregistration completion is the happens-before fence: every earlier
/// notification has returned and no later one can dereference the renderer.
@MainActor
protocol TerminalPaneRendererFence: AnyObject {
    func registerRenderer(
        _ surface: ghostty_terminal_surface_t,
        completion: @escaping @MainActor @Sendable (Result<Void, any Error>) -> Void
    )
    func unregisterRenderer(
        _ surface: ghostty_terminal_surface_t,
        completion: @escaping @MainActor @Sendable () -> Void
    )
}

/// MainActor owner of the renderer for one retained pane terminal. Normal pane
/// switches retain this object unchanged; only renderer failure replaces the
/// native renderer over the same terminal and UIView. Settings update the live
/// renderer in place. The backend supplies the terminal, its lifetime fence
/// and, when the native surface encodes input for it, the input writer.
@MainActor
final class TerminalPaneRenderer {
    /// Receives the bytes the native surface encodes from local input
    /// (`write_cb`).
    typealias InputWriter = @MainActor (Data) -> Bool

    let view: GhosttyKitSurfaceView

    private let app: ghostty_app_t
    private let terminal: any RetainedGhosttyTerminal
    private let fence: any TerminalPaneRendererFence
    private let writeInput: InputWriter?
    private let diagnosticName: String
    private let onRendererFailure: @MainActor () -> Void

    private struct NativeRenderer {
        let handle: ghostty_terminal_surface_t
        let control: GhosttyKitControlSurface
        let callbackBox: CallbackBox
    }

    private enum Lifecycle {
        case active
        case replacing
        case closing
        case closed
    }

    private var renderer: NativeRenderer?
    private(set) var managedSurface: GhosttyManagedSurface?
    /// A held frame gave way to the live terminal after a redraw (`GhosttyRedrawSettle`), for the session's log.
    var onRedrawSettled: ((GhosttyRedrawSettle.Summary) -> Void)?
    /// The pane's scroll route changed (`GhosttyManagedSurface.onScrollRouteChange`).
    var onScrollRouteChange: ((GhosttySurfaceScrollRoute) -> Void)?
    private var presented = false
    /// tmux's size for the pane, in cells, as the session last gave it.
    private var tmuxSize: (columns: UInt32, rows: UInt32)?
    private var focused = false
    private var sceneActive = true
    private var lifecycle = Lifecycle.active
    private var rendererFailureReported = false
    #if DEBUG
    var suppressFirstPublicationForTesting = false
    var suppressReplacementPublicationForTesting = false
    /// Holds back the pane's first frame this long after it came, as a slow device would
    /// (`VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS`).
    var firstFrameDelayForTesting = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_FIRST_FRAME_DELAY_MS"]
        .flatMap(Int.init).map { Duration.milliseconds($0) }
    /// When the frame the delay holds back first came.
    private var firstFrameHeldSince: ContinuousClock.Instant?
    private var firstFrameDelayCheck: Task<Void, Never>?
    #endif
    private var rendererIsAvailable = true
    private var hasPublishedFrame = false
    /// The pane draws its first picture off screen (`prepare()`), until it is presented in a window.
    private var isPreparing = false
    private var presentationFailure: TerminalDisconnectReason?
    private var firstFrameObservation: NSKeyValueObservation?
    private var firstFrameDeadline: Task<Void, Never>?
    /// How long the pane waits for its renderer's first frame before it asks again and says so, and before it fails.
    struct FirstFrameTimeouts {
        /// Past this the pane is slow: it keeps waiting, quietly, and asks for a frame every `retry`.
        var slow: Duration = .seconds(2)
        var retry: Duration = .seconds(1)
        /// Past this the renderer is taken as broken and the pane fails, to be repaired.
        var fail: Duration = .seconds(15)

        /// The app's own; a UI test can shorten `fail` with `VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS`.
        static var app: FirstFrameTimeouts {
            var timeouts = FirstFrameTimeouts()
            #if DEBUG
            if let fail = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_FIRST_FRAME_FAIL_MS"].flatMap(Int.init) {
                timeouts.fail = .milliseconds(fail)
            }
            #endif
            return timeouts
        }
    }
    var firstFrameTimeouts = FirstFrameTimeouts.app
    /// The time spent waiting for this renderer's first frame in earlier stretches, shown and in the foreground.
    private var frameWaitBanked: Duration = .zero
    /// When the current stretch of waiting began.
    private var frameWaitStretchStart: ContinuousClock.Instant?
    private var hasLoggedSlowFrame = false
    var onPresentationChange: (() -> Void)?

    /// Ready once a frame at the pane's size is in its view: in a window, or drawn off screen for the view to
    /// show the moment it is attached (`prepare()`).
    var presentation: TerminalPanePresentation {
        if let presentationFailure { return .failed(presentationFailure) }
        guard !isClosing, rendererIsAvailable, renderer != nil,
              view.window != nil || isPreparing else { return .pending }
        return hasPublishedFrame ? .ready : .awaitingFrame
    }

    /// The pane has published a frame from its current renderer.
    var hasDrawn: Bool { hasPublishedFrame }

    private var acceptsInput: Bool {
        lifecycle == .active && rendererIsAvailable && hasPublishedFrame && presentationFailure == nil
    }

    var inputControlSurface: GhosttyKitControlSurface? {
        acceptsInput ? renderer?.control : nil
    }

    private func observeFirstFrame() {
        firstFrameObservation = nil
        hasPublishedFrame = false
        resetFrameWait()
        guard let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer) else {
            failPresentation(.noPresentationLayer, message: "Terminal renderer has no presentation layer. Reconnect to try again.")
            return
        }
        let reference = LayerReference(layer)
        let relay = previewRelay
        firstFrameObservation = layer.observe(\.contents, options: [.initial, .new]) { _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let renderer = relay.renderer, let layer = reference.layer,
                          GhosttyIOSurfaceFrame.rendererLayer(in: renderer.view.layer) === layer
                    else { return }
                    renderer.recordFirstFrameIfPublished(on: layer)
                }
            }
        }
    }

    private func recordFirstFrameIfPublished(on layer: CALayer) {
        #if DEBUG
        guard !suppressFirstPublicationForTesting,
              replacementCompletion == nil || !suppressReplacementPublicationForTesting else { return }
        #endif
        guard lifecycle == .active, rendererIsAvailable, presentationFailure == nil,
              !hasPublishedFrame, isPreparing || (presented && sceneActive && view.window != nil),
              appliedDisplayMetrics == canonicalViewportMetrics,
              let dimensions = GhosttyIOSurfaceFrame.dimensions(in: layer),
              let match = Self.firstFrameMatch(
                  width: dimensions.width, height: dimensions.height, expected: canonicalViewportMetrics
              )
        else { return }
        #if DEBUG
        if let delay = firstFrameDelayForTesting {
            let shownAt = firstFrameHeldSince ?? .now
            firstFrameHeldSince = shownAt
            if ContinuousClock.now < shownAt + delay {
                firstFrameDelayCheck?.cancel()
                firstFrameDelayCheck = Task { @MainActor [weak self, weak layer] in
                    try? await Task.sleep(until: shownAt + delay)
                    guard !Task.isCancelled, let self, let layer else { return }
                    self.recordFirstFrameIfPublished(on: layer)
                }
                return
            }
        }
        #endif
        if match == .withinAPixel {
            // A frame a pixel off is one the renderer floored from a fractional size in points: shown rather than
            // left blank, and logged, as no layout should produce one.
            VoiceMuxLog.info(.terminal, "pane.firstFrameNearSize", [
                "pane": diagnosticName, "layer_frame": "\(dimensions.width)x\(dimensions.height)",
                "expected": expectedFrameSize,
            ])
        }
        hasPublishedFrame = true
        firstFrameObservation = nil
        managedSurface?.finishRendererReplacement(isAvailable: true)
        GhosttyRuntimeTrace.diagnostics(
            "terminalPane.firstFrame \(diagnosticName) attached=\(view.window != nil) size=\(dimensions.width)x\(dimensions.height)"
        )
        updatePresentationReadiness()
        finishReplacement(.replaced)
    }

    enum FirstFrameMatch: Equatable {
        case exact
        case withinAPixel
    }

    /// Whether a published frame `width` by `height` pixels is the surface's first, at `expected`'s size: exactly,
    /// or a pixel short or over on either side, which only rounding a fractional size in points gives (a row or a
    /// column is many pixels). Nil for any other size, as a frame drawn for an earlier size is.
    nonisolated static func firstFrameMatch(
        width: Int, height: Int, expected: GhosttySurfaceDisplayMetrics
    ) -> FirstFrameMatch? {
        let dw = abs(width - Int(expected.pixelWidth))
        let dh = abs(height - Int(expected.pixelHeight))
        if dw == 0, dh == 0 { return .exact }
        return dw <= 1 && dh <= 1 ? .withinAPixel : nil
    }

    /// Both initial presentation and renderer recovery wait only while this pane can be shown, or draws its
    /// first picture off screen. Hidden or detached time is not a renderer failure.
    private var isAwaitingFrame: Bool {
        lifecycle == .active && rendererIsAvailable && sceneActive
            && (isPreparing || (presented && view.window != nil))
            && !hasPublishedFrame && presentationFailure == nil
    }

    private func updatePresentationReadiness() {
        if !isAwaitingFrame {
            firstFrameDeadline?.cancel()
            firstFrameDeadline = nil
            // Hidden, detached or background time doesn't count toward the deadline.
            if let start = frameWaitStretchStart { frameWaitBanked += .now - start }
            frameWaitStretchStart = nil
        } else if firstFrameDeadline == nil {
            frameWaitStretchStart = .now
            firstFrameDeadline = Task { @MainActor [weak self] in await self?.awaitFirstFrame() }
        }
        onPresentationChange?()
    }

    /// A late first frame, as a slow or busy device draws one, isn't a broken renderer: the pane stays "Opening",
    /// asking for a frame again each `retry` once it is slow, and fails only after `fail` of waiting while shown.
    private func awaitFirstFrame() async {
        while true {
            let waited = frameWaited
            let timeouts = firstFrameTimeouts
            if waited >= timeouts.fail {
                firstFrameDeadline = nil
                failPresentation(.firstFrameTimeout, message: "Terminal did not publish its first frame. Reconnect to try again.")
                return
            }
            if waited >= timeouts.slow {
                if !hasLoggedSlowFrame {
                    hasLoggedSlowFrame = true
                    VoiceMuxLog.info(.terminal, "pane.firstFrameSlow", [
                        "pane": diagnosticName, "waited_ms": Self.milliseconds(waited),
                        "layer_frame": shownFrameSize, "expected": expectedFrameSize,
                    ])
                }
                _ = renderer?.control.requestFrame()
            }
            let next = waited < timeouts.slow ? timeouts.slow - waited : min(timeouts.retry, timeouts.fail - waited)
            try? await Task.sleep(for: next)
            guard !Task.isCancelled, isAwaitingFrame else { return }
        }
    }

    /// The time spent waiting for this renderer's first frame while shown and in the foreground.
    private var frameWaited: Duration {
        frameWaitBanked + (frameWaitStretchStart.map { .now - $0 } ?? .zero)
    }

    private func resetFrameWait() {
        frameWaitBanked = .zero
        frameWaitStretchStart = isAwaitingFrame && firstFrameDeadline != nil ? .now : nil
        hasLoggedSlowFrame = false
    }

    private static func milliseconds(_ duration: Duration) -> String { "\(Int(duration / .milliseconds(1)))" }

    /// The size of the frame in the renderer's layer, in pixels, for the log; "none" without one.
    private var shownFrameSize: String {
        GhosttyIOSurfaceFrame.rendererLayer(in: view.layer).flatMap { GhosttyIOSurfaceFrame.dimensions(in: $0) }
            .map { "\($0.width)x\($0.height)" } ?? "none"
    }

    private var expectedFrameSize: String {
        "\(canonicalViewportMetrics.pixelWidth)x\(canonicalViewportMetrics.pixelHeight)"
    }

    /// Why a pane failed to show, for the log; the message the user sees says it in words.
    enum PresentationFailureCause: String {
        case firstFrameTimeout = "first_frame_timeout"
        case noPresentationLayer = "no_presentation_layer"
        case replacementNotCreated = "replacement_not_created"
        case replacementNotRegistered = "replacement_not_registered"
        case replacementConfiguration = "replacement_configuration"
        case replacementViewport = "replacement_viewport"
        case notRecovered = "not_recovered"
        case rendererUnavailable = "renderer_unavailable"
        case configuration
        case failedWhileRegistering = "failed_while_registering"
    }

    func failPresentation(_ cause: PresentationFailureCause, message: String, error: (any Error)? = nil) {
        guard !isClosing, presentationFailure == nil else { return }
        let waited = frameWaited
        // Sizes and timings only: whether a frame came at all, and at what size against the one waited for.
        VoiceMuxLog.error(.terminal, "pane.presentationFailed", [
            "pane": diagnosticName,
            "cause": cause.rawValue,
            "waited_ms": waited > .zero ? Self.milliseconds(waited) : "none",
            "published": hasPublishedFrame,
            "layer_frame": shownFrameSize,
            "expected": expectedFrameSize,
            "attached": view.window != nil,
        ], error: error)
        frameWaitBanked = .zero
        frameWaitStretchStart = nil
        presentationFailure = TerminalDisconnectReason(kind: .runtime, message: message)
        rendererIsAvailable = false
        rendererFailureReported = true
        firstFrameObservation = nil
        firstFrameDeadline?.cancel()
        firstFrameDeadline = nil
        cancelFramePublicationWait()
        beginRendererRecovery()
        applyPresentationActivity()
        finishReplacement(.failed)
    }

    private func finishReplacement(_ result: RendererReplacementResult) {
        let completion = replacementCompletion
        replacementCompletion = nil
        completion?(result)
    }

    private var closeCompletions: [@MainActor @Sendable () -> Void] = []
    private var framePublicationWait: FramePublicationWait?
    private var replacementCompletion: (@MainActor (RendererReplacementResult) -> Void)?
    private let previewRelay = PreviewRelay()
    private var currentTheme: TerminalTheme
    private var canonicalViewportMetrics: GhosttySurfaceDisplayMetrics
    /// Rows past the canonical grid that `canonicalViewportMetrics` includes, drawn under the toolbar.
    var bottomOverscanRows: UInt16 = 0
    private var appliedBottomOverscanRows: UInt16?
    /// Rows before the canonical grid that `canonicalViewportMetrics` includes, drawn under the top bars.
    var topOverscanRows: UInt16 = 0
    private var appliedTopOverscanRows: UInt16?
    private var appliedDisplayMetrics: GhosttySurfaceDisplayMetrics

    enum CreateError: Error {
        case surfaceCreationFailed(ghostty_terminal_surface_result_e)
        case registrationFailed(any Error)
    }

    enum RendererReplacementResult: Equatable {
        case replaced
        case busy
        case failed
    }

    private final class FailureRelay {
        weak var renderer: TerminalPaneRenderer?
    }

    private final class FramePublicationWait: @unchecked Sendable {
        let sourceRect: CGRect
        var observation: NSKeyValueObservation?
        var continuation: CheckedContinuation<GhosttyIOSurfaceFrame?, Never>?
        var timeoutTask: Task<Void, Never>?

        init(sourceRect: CGRect) {
            self.sourceRect = sourceRect
        }
    }

    /// What a preview's layout needs of the pane, in the pane's pixels.
    struct PickerPreviewGeometry {
        let cellWidth: Int
        let cellHeight: Int
        /// The top of the cursor's row; nil without a cursor.
        let cursorRowTop: CGFloat?
        let contentScale: CGFloat
    }

    private final class PreviewRelay: @unchecked Sendable {
        weak var renderer: TerminalPaneRenderer?
    }

    private static let framePublicationTimeout: Duration = .seconds(2)

    private final class LayerReference: @unchecked Sendable {
        weak var layer: CALayer?

        init(_ layer: CALayer) {
            self.layer = layer
        }
    }

    private final class CallbackBox: @unchecked Sendable {
        let failureRelay: FailureRelay
        let writeInput: InputWriter?

        init(failureRelay: FailureRelay, writeInput: InputWriter?) {
            self.failureRelay = failureRelay
            self.writeInput = writeInput
        }

        static let writeCallback: ghostty_terminal_surface_write_cb = { userdata, pointer, count in
            // ghostty.h: write_cb fires only from terminal-surface input
            // operations on the presentation-owner thread, never from the
            // output feed.
            assert(Thread.isMainThread)
            guard let userdata else { return false }
            let box = Unmanaged<CallbackBox>.fromOpaque(userdata).takeUnretainedValue()
            guard count > 0 else { return true }
            guard let pointer, let writeInput = box.writeInput else { return false }
            let bytes = Data(bytes: pointer, count: count)
            return MainActor.assumeIsolated { writeInput(bytes) }
        }

        static let healthCallback: ghostty_terminal_surface_renderer_health_cb = { userdata, health in
            guard health == GHOSTTY_RENDERER_HEALTH_UNHEALTHY, let userdata else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async { [weak relay = box.failureRelay] in
                MainActor.assumeIsolated { relay?.renderer?.rendererDidFail() }
            }
        }
    }

    static func create(
        app: ghostty_app_t,
        terminal: any RetainedGhosttyTerminal,
        fence: any TerminalPaneRendererFence,
        writeInput: InputWriter?,
        baseConfig: ghostty_terminal_surface_config_s,
        metrics: GhosttySurfaceDisplayMetrics,
        theme: TerminalTheme,
        diagnosticName: String,
        onRendererFailure: @escaping @MainActor () -> Void,
        completion: @escaping @MainActor (Result<TerminalPaneRenderer, CreateError>) -> Void
    ) {
        let relay = FailureRelay()
        let callbackBox = CallbackBox(failureRelay: relay, writeInput: writeInput)
        let view = GhosttyKitSurfaceView(frame: CGRect(
            x: 0,
            y: 0,
            width: Double(metrics.pixelWidth) / metrics.contentScale,
            height: Double(metrics.pixelHeight) / metrics.contentScale
        ))
        view.contentScaleFactor = metrics.contentScale
        view.applyTerminalTheme(theme)

        var config = configured(
            baseConfig,
            view: view,
            metrics: metrics,
            callbackBox: callbackBox,
            visible: false,
            focused: false
        )
        var nativeSurface: ghostty_terminal_surface_t?
        let result = ghostty_terminal_surface_new(
            app,
            terminal.handle,
            &config,
            &nativeSurface
        )
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK, let nativeSurface else {
            completion(.failure(.surfaceCreationFailed(result)))
            return
        }
        view.alignGhosttyRendererSublayers()

        let renderer = TerminalPaneRenderer(
            app: app,
            terminal: terminal,
            fence: fence,
            writeInput: writeInput,
            diagnosticName: diagnosticName,
            view: view,
            surface: nativeSurface,
            metrics: metrics,
            theme: theme,
            callbackBox: callbackBox,
            failureRelay: relay,
            onRendererFailure: onRendererFailure
        )
        relay.renderer = renderer
        fence.registerRenderer(nativeSurface) { result in
            switch result {
            case .success:
                completion(.success(renderer))
            case .failure(let error):
                renderer.destroyUnregisteredRenderer()
                completion(.failure(.registrationFailed(error)))
            }
        }
    }

    private init(
        app: ghostty_app_t,
        terminal: any RetainedGhosttyTerminal,
        fence: any TerminalPaneRendererFence,
        writeInput: InputWriter?,
        diagnosticName: String,
        view: GhosttyKitSurfaceView,
        surface: ghostty_terminal_surface_t,
        metrics: GhosttySurfaceDisplayMetrics,
        theme: TerminalTheme,
        callbackBox: CallbackBox,
        failureRelay: FailureRelay,
        onRendererFailure: @escaping @MainActor () -> Void
    ) {
        self.app = app
        self.terminal = terminal
        self.fence = fence
        self.writeInput = writeInput
        self.diagnosticName = diagnosticName
        self.view = view
        self.onRendererFailure = onRendererFailure
        canonicalViewportMetrics = metrics
        appliedDisplayMetrics = metrics
        currentTheme = theme
        let control = GhosttyKitControlSurface(
            surface: surface,
            scaleFactor: metrics.contentScale,
            onFailure: { [failureRelay] _ in
                failureRelay.renderer?.rendererDidFail()
            }
        )
        renderer = NativeRenderer(handle: surface, control: control, callbackBox: callbackBox)
        previewRelay.renderer = self
        view.onWindowAttachmentChange = { [weak self] in
            // didMoveToWindow can run inside a SwiftUI view update, where
            // publishing observable state is not allowed. Apply on the next
            // main-queue turn and read attachment from the view then.
            DispatchQueue.main.async { [weak self] in self?.applyPresentationActivity() }
        }
        observeFirstFrame()
    }

    var rawSurface: ghostty_terminal_surface_t? { renderer?.handle }

    /// The pane's managed surface, made once, when tmux first shows the pane's window. An existing one is returned as it is.
    func screenSurface(id: UUID, inputSink: any TerminalPaneInputSink) -> GhosttyManagedSurface {
        if let managedSurface {
            precondition(
                managedSurface.id == id,
                "managed surface identity must remain stable for one pane"
            )
            return managedSurface
        }
        guard let renderer else {
            preconditionFailure("first screen surface requires a registered renderer")
        }

        let managed = GhosttyManagedSurface(
            id: id,
            view: view,
            controlSurface: renderer.control,
            inputSink: inputSink,
            interactionState: renderer.control.interactionState()
        )
        managedSurface = managed
        managed.tmuxCells = tmuxSize
        managed.onRedrawSettled = { [weak self] in self?.onRedrawSettled?($0) }
        managed.onScrollRouteChange = { [weak self] in self?.onScrollRouteChange?($0) }
        managed.finishRendererReplacement(isAvailable: rendererIsAvailable && hasPublishedFrame)
        applyPresentationActivity()
        return managed
    }

    func setPresented(_ presented: Bool) {
        guard lifecycle != .closed, lifecycle != .closing else { return }
        guard self.presented != presented else { return }
        // The focused pane's frame as it hides, before Ghostty releases the buffers it's drawn in: the frame a
        // switch's hold reads next, as the pane shown alone (zoomed, or a window of one) gives way to another.
        if !presented, focused { managedSurface?.keepFrameAsItHides() }
        self.presented = presented
        applyPresentationActivity()
    }

    func setFocused(_ focused: Bool) {
        guard lifecycle != .closed, lifecycle != .closing else { return }
        guard self.focused != focused else { return }
        self.focused = focused
        applyPresentationActivity()
    }

    func setSceneActive(_ active: Bool) {
        guard lifecycle != .closed, lifecycle != .closing else { return }
        guard active != sceneActive else { return }
        sceneActive = active
        if !active { managedSurface?.endRedrawSettleForInactiveScene() }
        applyPresentationActivity()
    }

    func refreshInteractionState() {
        managedSurface?.refreshInteractionState()
    }

    /// The terminal's size in cells and pixels as Ghostty has it; nil without a renderer.
    func surfaceSize() -> ghostty_surface_size_s? {
        renderer?.control.currentSize()
    }

    /// The pane's terminal changed: new output, or tmux replacing its contents.
    func terminalDidChange() {
        managedSurface?.terminalDidChange()
    }

    @discardableResult
    func updateDisplay(metrics: GhosttySurfaceDisplayMetrics) -> Bool {
        let resized = metrics != canonicalViewportMetrics
        canonicalViewportMetrics = metrics
        // The native replacement owns the old renderer until unregister is
        // acknowledged. Installation and registration apply the latest size.
        guard lifecycle != .replacing else { return true }
        let applied = applyDisplayMetrics(metrics)
        // A pane drawing off screen draws again at its new size, which its first picture must have.
        if applied, resized, isPreparing {
            observeFirstFrame()
            updatePresentationReadiness()
            renderer?.control.requestFrame()
        } else if applied, let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer) {
            recordFirstFrameIfPublished(on: layer)
        }
        return applied
    }

    /// Has the hidden renderer draw a frame of its terminal at the pane's size, so its view shows a complete
    /// picture the moment it is attached: `presentation` reads ready once that frame is in, before the view
    /// is in a window, as a pane of a tab coming on screen needs. Ghostty draws a hidden surface's frame on
    /// request (`ghostty_terminal_surface_request_frame`). The pane then shows as any other once presented
    /// in a window.
    func prepare() {
        guard lifecycle == .active, !presented, !isPreparing else { return }
        isPreparing = true
        guard !hasPublishedFrame else { return updatePresentationReadiness() }
        updatePresentationReadiness()
        renderer?.control.requestFrame()
    }

    @discardableResult
    func applyTerminalConfiguration(theme: TerminalTheme) -> Bool {
        currentTheme = theme
        guard lifecycle != .replacing else { return true }
        guard lifecycle == .active, presentationFailure == nil, let renderer else { return false }
        let result = ghostty_terminal_surface_update_config(renderer.handle)
        guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK else {
            // The name is a field, never part of the event: nothing in it is read as a format.
            VoiceMuxLog.error(.terminal, "pane.configUpdateFailed", ["pane": diagnosticName, "result": String(describing: result)])
            return false
        }
        view.applyTerminalTheme(theme)
        managedSurface?.notifyLocalSelectionGeometryChanged()
        return true
    }

    func replaceRenderer(
        baseConfig: ghostty_terminal_surface_config_s,
        metrics: GhosttySurfaceDisplayMetrics,
        theme: TerminalTheme,
        completion: @escaping @MainActor (RendererReplacementResult) -> Void
    ) {
        guard lifecycle == .active, replacementCompletion == nil, presentationFailure == nil else {
            completion(lifecycle == .replacing || replacementCompletion != nil ? .busy : .failed)
            return
        }
        lifecycle = .replacing
        currentTheme = theme
        replacementCompletion = completion
        canonicalViewportMetrics = metrics
        rendererIsAvailable = false
        hasPublishedFrame = false
        firstFrameObservation = nil
        rendererFailureReported = true
        renderer?.callbackBox.failureRelay.renderer = nil
        cancelFramePublicationWait()
        beginRendererRecovery()
        updatePresentationReadiness()

        let installReplacement = { [self] in
            guard lifecycle == .replacing else {
                finishCloseIfRendererless()
                finishReplacement(.failed)
                return
            }
            let metrics = canonicalViewportMetrics
            let relay = FailureRelay()
            let callbackBox = CallbackBox(failureRelay: relay, writeInput: writeInput)
            view.applyTerminalTheme(currentTheme)
            view.frame.size = CGSize(
                width: Double(metrics.pixelWidth) / metrics.contentScale,
                height: Double(metrics.pixelHeight) / metrics.contentScale
            )
            view.contentScaleFactor = metrics.contentScale
            appliedDisplayMetrics = metrics
            // A replacement native surface starts without overscan.
            appliedBottomOverscanRows = nil
            appliedTopOverscanRows = nil
            var config = Self.configured(
                baseConfig, view: view, metrics: metrics, callbackBox: callbackBox,
                visible: false, focused: false
            )
            var replacement: ghostty_terminal_surface_t?
            let result = ghostty_terminal_surface_new(app, terminal.handle, &config, &replacement)
            guard result == GHOSTTY_TERMINAL_SURFACE_RESULT_OK, let replacement else {
                lifecycle = .active
                failPresentation(
                    .replacementNotCreated, message: "Terminal renderer could not recover. Reconnect to try again.",
                    error: CreateError.surfaceCreationFailed(result)
                )
                return
            }
            view.alignGhosttyRendererSublayers()
            let wrapper = GhosttyKitControlSurface(
                surface: replacement, scaleFactor: metrics.contentScale,
                onFailure: { [relay] _ in relay.renderer?.rendererDidFail() }
            )
            renderer = NativeRenderer(handle: replacement, control: wrapper, callbackBox: callbackBox)
            relay.renderer = self
            rendererFailureReported = false
            fence.registerRenderer(replacement) { [self] result in
                guard case .success = result else {
                    let failure: (any Error)? = if case .failure(let error) = result { error } else { nil }
                    relay.renderer = nil
                    wrapper.invalidate()
                    ghostty_terminal_surface_free(replacement)
                    renderer = nil
                    if lifecycle == .closing {
                        finishCloseIfRendererless()
                    } else {
                        lifecycle = .active
                        failPresentation(
                            .replacementNotRegistered, message: "Terminal renderer could not recover. Reconnect to try again.",
                            error: failure
                        )
                    }
                    return
                }
                guard lifecycle != .closing else {
                    fence.unregisterRenderer(replacement) { [self] in
                        relay.renderer = nil
                        wrapper.invalidate()
                        ghostty_terminal_surface_free(replacement)
                        renderer = nil
                        finishCloseIfRendererless()
                    }
                    return
                }
                lifecycle = .active
                managedSurface?.replaceControlSurface(wrapper)
                guard presentationFailure == nil else { return }
                rendererIsAvailable = true
                guard applyTerminalConfiguration(theme: currentTheme) else {
                    failPresentation(.replacementConfiguration, message: "Terminal renderer could not apply its configuration. Reconnect to try again.")
                    return
                }
                guard applyDisplayMetrics(canonicalViewportMetrics) else {
                    failPresentation(.replacementViewport, message: "Terminal renderer could not apply its viewport. Reconnect to try again.")
                    return
                }
                observeFirstFrame()
                applyPresentationActivity()
            }
        }

        guard let oldRenderer = renderer else {
            installReplacement()
            return
        }
        fence.unregisterRenderer(oldRenderer.handle) { [self] in
            oldRenderer.control.invalidate()
            ghostty_terminal_surface_free(oldRenderer.handle)
            if renderer?.handle == oldRenderer.handle { renderer = nil }
            guard lifecycle != .closing else {
                finishCloseIfRendererless()
                return
            }
            installReplacement()
        }
    }

    var isClosing: Bool { lifecycle == .closing || lifecycle == .closed }

    func close(completion: @escaping @MainActor @Sendable () -> Void = {}) {
        if lifecycle == .closed {
            completion()
            return
        }
        closeCompletions.append(completion)
        guard lifecycle != .closing else { return }
        let wasReplacing = lifecycle == .replacing
        lifecycle = .closing
        firstFrameObservation = nil
        updatePresentationReadiness()
        view.onWindowAttachmentChange = nil
        onPresentationChange = nil
        onScrollRouteChange = nil
        finishReplacement(.failed)
        cancelFramePublicationWait()
        previewRelay.renderer = nil
        renderer?.callbackBox.failureRelay.renderer = nil
        managedSurface?.prepareForPermanentRemoval()
        guard !wasReplacing else { return }
        guard let renderer else {
            finishCloseIfRendererless()
            return
        }
        fence.unregisterRenderer(renderer.handle) { [self] in
            renderer.control.invalidate()
            ghostty_terminal_surface_free(renderer.handle)
            if self.renderer?.handle == renderer.handle { self.renderer = nil }
            finishCloseIfRendererless()
        }
    }

    /// Cancel a pending picker frame before pane selection owns the surface.
    /// Invalidating the observation prevents a delayed preview completion
    /// from racing the pane's presentation.
    func cancelPickerCaptureForPresentation() {
        cancelFramePublicationWait()
    }

    var pickerPreviewGeometry: PickerPreviewGeometry? {
        guard lifecycle == .active, let renderer else { return nil }
        let size = renderer.control.currentSize()
        guard size.cell_width_px > 0, size.cell_height_px > 0 else { return nil }
        let scale = CGFloat(canonicalViewportMetrics.contentScale)
        return PickerPreviewGeometry(
            cellWidth: Int(size.cell_width_px),
            cellHeight: Int(size.cell_height_px),
            cursorRowTop: renderer.control.cursorGeometry().map { $0.minY * scale },
            contentScale: scale
        )
    }

    /// The pixels of `sourceRect` in the pane's frame: the frame on screen, or the next one a pane
    /// that isn't on screen publishes.
    func capturePickerFrame(
        columns: UInt32,
        rows: UInt32,
        sourceRect: CGRect
    ) async -> GhosttyIOSurfaceFrame? {
        guard lifecycle == .active,
              framePublicationWait == nil,
              replacementCompletion == nil, rendererIsAvailable, presentationFailure == nil,
              columns > 0, rows > 0,
              let renderer,
              let rendererLayer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer)
        else { return nil }
        let current = renderer.control.currentSize()

        guard (current.columns == columns && current.rows == rows)
                || isViewportSized(current)
        else { return nil }

        if presented {
            return try? GhosttyIOSurfaceFrame.read(from: rendererLayer, sourceRect: sourceRect)
        }
        return await matchingPublication(on: rendererLayer, sourceRect: sourceRect)
    }

    func reportRendererFailure() { rendererDidFail() }

    private func rendererDidFail() {
        guard !isClosing, !rendererFailureReported, presentationFailure == nil else { return }
        if replacementCompletion != nil {
            failPresentation(.notRecovered, message: "Terminal renderer could not recover. Reconnect to try again.")
            return
        }
        guard lifecycle == .active else { return }
        rendererFailureReported = true
        rendererIsAvailable = false
        firstFrameObservation = nil
        cancelFramePublicationWait()
        updatePresentationReadiness()
        beginRendererRecovery()
        onRendererFailure()
    }

    #if DEBUG
    var isAwaitingReplacementFrameForTesting: Bool {
        lifecycle == .active && replacementCompletion != nil
    }
    func rendererFailureCallbackForTesting() -> () -> Void {
        let relay = renderer?.callbackBox.failureRelay
        return { [weak relay] in relay?.renderer?.rendererDidFail() }
    }
    #endif

    private func beginRendererRecovery() {
        guard let managedSurface else { return }
        // Keep the last successful frame until recovery succeeds. A failed
        // replacement may already have published pixels that are not usable.
        let snapshot = managedSurface.rendererRecoverySnapshot == nil ? currentRendererSnapshot() : nil
        managedSurface.beginRendererRecovery(snapshot: snapshot)
    }

    /// tmux's size for the pane, given before the surface takes it. A change makes full-screen programs
    /// (Claude Code, say) clear and reprint, so a pane on screen holds the frame it shows over that redraw,
    /// and a hold already over it waits for that redraw too: one from the client size sent goes back to waiting
    /// for the reprint's first output, which only now can start. A hold starts here for a size the app didn't send
    /// (another client's, or a split pane's layout change), and for panes other than the focused one. Overscan rows
    /// under the bars are the app's alone and never start one. A pane not on screen holds nothing, but a switch to it
    /// soon after waits for its reprint (`GhosttyManagedSurface.noteTmuxSizeOffScreen`): a zoomed window's hidden pane
    /// gets the window's size just before it shows.
    /// Whether the pane holds its frame over a redraw (`GhosttyManagedSurface.isHoldingRedraw`).
    var isHoldingRedraw: Bool { managedSurface?.isHoldingRedraw ?? false }

    func noteTmuxSize(columns: UInt32, rows: UInt32) {
        let previous = tmuxSize
        tmuxSize = (columns, rows)
        managedSurface?.tmuxCells = (columns, rows)
        guard let previous, previous != (columns, rows), let managedSurface else { return }
        // The pane's terminal rewraps, or is recaptured, at the new size.
        managedSurface.noteHistoryRewritten()
        // The tall grid follows the bottom again, after the hold below, if any, has its frame (`resetGridScroll`).
        defer { managedSurface.resetGridScroll() }
        guard managedSurface.isHoldingRedraw || isOnScreenForRedrawHold else {
            managedSurface.noteTmuxSizeOffScreen()
            return
        }
        managedSurface.beginRedrawSettleForTmuxSize(isSceneActive: sceneActive) { managedSurface.currentFrame() }
    }

    /// The pane's program sent output after a switch to the pane (`TmuxSwitchOutputScanner`): the reprint a switch's
    /// hold over it waits for has begun.
    func noteProgramOutput() {
        managedSurface?.noteProgramOutput()
    }

    /// The app sent tmux a new client size at `sentAt`. The focused pane holds the frame it shows from then, rather
    /// than from tmux's layout change a round trip later (`noteTmuxSize`, which then only extends the hold): the
    /// surface keeps tmux's old size until that change, so its frame is still the old size's whole picture, which
    /// the reprint then replaces. Other panes hold from their own layout change. Until that change the surface is
    /// the old size, which the new view crops, so the hold lasts until it comes (`awaitsLayout`), to its cap at most.
    func noteClientSizeSent(at sentAt: ContinuousClock.Instant = .now) {
        guard focused, let managedSurface, managedSurface.isHoldingRedraw || isOnScreenForRedrawHold else { return }
        managedSurface.beginRedrawSettle(.resize, isSceneActive: sceneActive, at: sentAt, awaitsLayout: true) {
            managedSurface.currentFrame()
        }
    }

    /// The pane's program ended a synchronized update (DEC mode 2026): a hold over its reprint ends soon after.
    /// True when it does.
    @discardableResult
    func noteSynchronizedUpdateEnded() -> Bool {
        managedSurface?.noteSynchronizedUpdateEnded() ?? false
    }

    /// Whether the pane shows a frame a redraw hold could take. On screen is the view's window, not `presented`:
    /// a pane switched to shows before the session presents it.
    private var isOnScreenForRedrawHold: Bool {
        lifecycle == .active && view.window != nil && hasPublishedFrame && rendererIsAvailable
    }

    /// What a clear did to the pane (`noteCleared`), as `pane.cleared` logs it.
    enum ClearOutcome: String, Equatable {
        /// The frame on screen is held over the reprint.
        case held
        /// A hold already covers the pane, and goes on as it was; a clear marks its reprint begun.
        case holding
        /// A hold already covered the pane, and now waits for the rest of the program's update
        /// (`noteRenderHoldTimedOut`).
        case extended
        /// The pane isn't on screen, as `noteTmuxSize` has it, or the frame couldn't be read.
        case offScreen = "off_screen"
        /// The pane is scrolled up with no place kept (`GhosttyManagedSurface.scrolledAnchor`), or for a render hold's
        /// timeout: no frame is held.
        case scrolledUp = "scrolled_up"
        /// The render hold's timeout reached main after the block's `totalFreezeCap`: no hold is started or
        /// extended, and one already up ends at once.
        case tooLate = "too_late"
        /// The clear reached main too late (`GhosttyRedrawSettle.clearHopLimit`): the frame on screen may already
        /// be the cleared one.
        case late
    }

    /// How late a clear's or a render hold timeout's hop to main may be and still hold the frame: the app's
    /// `GhosttyRedrawSettle.clearHopLimit`. Tests that feed a clear through the controller on a loaded simulator, whose
    /// main can be busy for longer, widen it.
    var clearHopLimit = GhosttyRedrawSettle.clearHopLimit

    /// tmux paused the pane (`TmuxPauseScanner`): the client's recapture of it follows, and can rewrite its history in
    /// place (`GhosttyManagedSurface.noteHistoryRewritten`).
    func notePanePaused() {
        managedSurface?.noteHistoryRewritten()
        managedSurface?.noteOutputPaused()
    }

    /// tmux continued the paused pane, and the client's recapture, which ends with the continue, is in its terminal: a
    /// switch's hold over it ends soon after (`GhosttyRedrawSettle.noteOutputResumed`).
    func notePaneContinued() {
        managedSurface?.noteOutputResumed()
    }

    /// The pane's output cleared its screen and history (`TmuxClearScanner`) at `scannedAt`, as Ink does before
    /// it reprints, and the chunk that does was fed after this was sent. A pane on screen holds the frame it shows
    /// over the reprint, if the clear arrived on time to find that frame still from before it: at its bottom, or
    /// scrolled up to a place it keeps, which is put back once the reprint is in.
    @discardableResult
    func noteCleared(scannedAt: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> ClearOutcome {
        guard let managedSurface else { return .offScreen }
        managedSurface.noteHistoryRewritten()
        // The tall grid's document starts again from the reprint's rows: under a held frame, once it goes.
        defer { managedSurface.resetGridScroll() }
        if managedSurface.isHoldingRedraw {
            // A resize's reprint begins with this clear: the end of its update is the reprint's.
            managedSurface.noteRedrawClear()
            return .holding
        }
        return holdFrameOverReprint(managedSurface, foundAt: scannedAt, now: now, keepsPlace: true)
    }

    /// The fork ended the pane's render hold at `endedAt`, on the controller's queue, because the program's
    /// synchronized update ran past `TmuxSessionController.defaultRenderHoldTimeout`; the pane's renderer is woken
    /// after this was sent, and would draw the half-done update. A hold already over the pane waits for the update's
    /// rest (`extended`); with none, a pane on screen and at its bottom holds the frame it shows, the one from before
    /// the update, as for a clear and under the same guards, since a frame taken late may be the half-done update.
    @discardableResult
    func noteRenderHoldTimedOut(
        endedAt: ContinuousClock.Instant,
        blockBegan: ContinuousClock.Instant,
        now: ContinuousClock.Instant = .now
    ) -> ClearOutcome {
        guard let managedSurface else { return .offScreen }
        // The block's freeze, the render hold's and this hold's together, is `totalFreezeCap`; past it, nothing starts
        // or extends, and a hold already up ends at once (its caps move to a deadline already past).
        let freezeBegan = GhosttyRedrawSettle.freezeBegan(
            holdStart: managedSurface.redrawHoldStart, blockBegan: blockBegan
        )
        let isTooLate = now - freezeBegan >= GhosttyRedrawSettle.totalFreezeCap
        if managedSurface.isHoldingRedraw {
            let extended = managedSurface.extendRedrawSettleForRenderHoldTimeout(blockBegan: blockBegan)
            return isTooLate ? .tooLate : extended ? .extended : .holding
        }
        if isTooLate { return .tooLate }
        let outcome = holdFrameOverReprint(managedSurface, foundAt: endedAt, now: now)
        // A hold the timeout started counts its caps from it already; they don't move again.
        if outcome == .held { managedSurface.extendRedrawSettleForRenderHoldTimeout(blockBegan: blockBegan) }
        return outcome
    }

    /// Holds the frame the pane shows as a `clear` hold, for a redraw found on the controller's queue at `foundAt`
    /// and heard of on main at `now`, when the pane is on screen, heard of it in time, and at its bottom, or, when
    /// `keepsPlace`, scrolled up to a kept place (`GhosttyManagedSurface.beginRedrawSettleKeepingPlace`).
    private func holdFrameOverReprint(
        _ managedSurface: GhosttyManagedSurface,
        foundAt: ContinuousClock.Instant,
        now: ContinuousClock.Instant,
        keepsPlace: Bool = false
    ) -> ClearOutcome {
        guard lifecycle == .active, view.window != nil, hasPublishedFrame, rendererIsAvailable, sceneActive else {
            return .offScreen
        }
        let isAtBottom = managedSurface.followedScrollPosition == .bottom
        guard isAtBottom || (keepsPlace && managedSurface.scrolledAnchor != nil) else { return .scrolledUp }
        guard GhosttyRedrawSettle.isClearHopOnTime(scannedAt: foundAt, at: now, limit: clearHopLimit) else { return .late }
        if isAtBottom {
            managedSurface.beginRedrawSettle(.clear, isSceneActive: sceneActive) { managedSurface.currentFrame() }
        } else {
            managedSurface.beginRedrawSettleKeepingPlace(isSceneActive: sceneActive)
        }
        return managedSurface.isHoldingRedraw ? .held : .offScreen
    }

    private func currentRendererSnapshot() -> CGImage? {
        guard let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer),
              let frame = try? GhosttyIOSurfaceFrame.read(from: layer)
        else { return nil }
        return try? frame.image()
    }

    private func applyPresentationActivity() {
        guard lifecycle == .active else {
            updatePresentationReadiness()
            return
        }
        if presented, view.window != nil {
            isPreparing = false
        } else if isPreparing, sceneActive, !hasPublishedFrame {
            // Asked again as the pane's state changes until its first picture is in; Ghostty coalesces requests.
            renderer?.control.requestFrame()
        }
        let visible = presented && sceneActive && presentationFailure == nil
        let active = focused && visible
        if let managedSurface {
            managedSurface.setFocused(active)
            managedSurface.setVisible(visible)
        } else {
            _ = renderer?.control.setFocused(active)
            _ = renderer?.control.setVisible(visible)
        }
        if let layer = GhosttyIOSurfaceFrame.rendererLayer(in: view.layer) {
            recordFirstFrameIfPublished(on: layer)
        }
        updatePresentationReadiness()
    }

    private func destroyUnregisteredRenderer() {
        lifecycle = .closed
        firstFrameObservation = nil
        firstFrameDeadline?.cancel()
        view.onWindowAttachmentChange = nil
        cancelFramePublicationWait()
        previewRelay.renderer = nil
        renderer?.callbackBox.failureRelay.renderer = nil
        renderer?.control.invalidate()
        if let renderer { ghostty_terminal_surface_free(renderer.handle) }
        renderer = nil
    }

    private func finishCloseIfRendererless() {
        guard lifecycle == .closing, renderer == nil else { return }
        lifecycle = .closed
        let completions = closeCompletions
        closeCompletions.removeAll()
        for completion in completions { completion() }
    }

    private static func configured(
        _ base: ghostty_terminal_surface_config_s,
        view: GhosttyKitSurfaceView,
        metrics: GhosttySurfaceDisplayMetrics,
        callbackBox: CallbackBox,
        visible: Bool,
        focused: Bool
    ) -> ghostty_terminal_surface_config_s {
        var config = base
        config.platform_tag = GHOSTTY_PLATFORM_IOS
        config.platform = ghostty_platform_u(ios: ghostty_platform_ios_s(
            uiview: Unmanaged.passUnretained(view).toOpaque()
        ))
        config.userdata = Unmanaged.passUnretained(callbackBox).toOpaque()
        config.renderer_health_cb = CallbackBox.healthCallback
        config.write_cb = callbackBox.writeInput == nil ? nil : CallbackBox.writeCallback
        config.scale_factor = metrics.contentScale
        config.width_px = metrics.pixelWidth
        config.height_px = metrics.pixelHeight
        config.visible = visible
        config.focused = focused
        return config
    }

    private func matchingPublication(
        on layer: CALayer,
        sourceRect: CGRect
    ) async -> GhosttyIOSurfaceFrame? {
        // Drain stale display invalidation before observing the next renderer
        // publication.
        layer.displayIfNeeded()
        return await withCheckedContinuation { continuation in
            guard !Task.isCancelled, framePublicationWait == nil else {
                continuation.resume(returning: nil)
                return
            }
            let wait = FramePublicationWait(sourceRect: sourceRect)
            let layerReference = LayerReference(layer)
            let relay = previewRelay
            wait.continuation = continuation
            framePublicationWait = wait
            wait.timeoutTask = Task { @MainActor [weak self, weak wait] in
                try? await Task.sleep(for: Self.framePublicationTimeout)
                guard !Task.isCancelled, let self, let wait else { return }
                self.finishFramePublicationWait(wait, publication: nil)
            }
            wait.observation = layer.observe(\.contents, options: [.new]) { [weak wait] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let renderer = relay.renderer,
                              let wait,
                              let layer = layerReference.layer
                        else { return }
                        renderer.finishFramePublicationIfMatching(wait, layer: layer)
                    }
                }
            }
            guard renderer?.control.requestFrame() == true else {
                finishFramePublicationWait(wait, publication: nil)
                return
            }
        }
    }

    private func finishFramePublicationIfMatching(
        _ wait: FramePublicationWait,
        layer: CALayer
    ) {
        guard framePublicationWait === wait,
              GhosttyIOSurfaceFrame.dimensions(in: layer) != nil
        else { return }

        let frame: GhosttyIOSurfaceFrame
        do {
            frame = try GhosttyIOSurfaceFrame.read(from: layer, sourceRect: wait.sourceRect)
        } catch {
            GhosttyRuntimeTrace.diagnostics(
                "terminalPane.frameRead failed \(diagnosticName) error=\(String(describing: error))"
            )
            finishFramePublicationWait(wait, publication: nil)
            return
        }
        finishFramePublicationWait(wait, publication: frame)
    }

    private func finishFramePublicationWait(
        _ wait: FramePublicationWait,
        publication: GhosttyIOSurfaceFrame?
    ) {
        guard framePublicationWait === wait else { return }
        wait.timeoutTask?.cancel()
        wait.timeoutTask = nil
        wait.observation?.invalidate()
        wait.observation = nil
        framePublicationWait = nil
        let continuation = wait.continuation
        wait.continuation = nil
        continuation?.resume(returning: publication)
    }

    private func cancelFramePublicationWait() {
        guard let wait = framePublicationWait else { return }
        finishFramePublicationWait(wait, publication: nil)
    }

    private func isViewportSized(_ size: ghostty_surface_size_s) -> Bool {
        size.width_px == canonicalViewportMetrics.pixelWidth
            && size.height_px == canonicalViewportMetrics.pixelHeight
    }

    private func applyDisplayMetrics(
        _ metrics: GhosttySurfaceDisplayMetrics
    ) -> Bool {
        guard let renderer,
              metrics.contentScale == canonicalViewportMetrics.contentScale
        else { return false }
        if appliedBottomOverscanRows != bottomOverscanRows {
            guard renderer.control.setBottomOverscanRows(bottomOverscanRows) else { return false }
            appliedBottomOverscanRows = bottomOverscanRows
        }
        if appliedTopOverscanRows != topOverscanRows {
            guard renderer.control.setTopOverscanRows(topOverscanRows) else { return false }
            appliedTopOverscanRows = topOverscanRows
        }
        if metrics == appliedDisplayMetrics { return true }
        view.frame.size = CGSize(
            width: Double(metrics.pixelWidth) / metrics.contentScale,
            height: Double(metrics.pixelHeight) / metrics.contentScale
        )
        view.contentScaleFactor = metrics.contentScale
        view.alignGhosttyRendererSublayers()
        guard renderer.control.updateDisplay(metrics: metrics) else {
            return false
        }
        appliedDisplayMetrics = metrics
        // Selection geometry is in surface pixels.
        managedSurface?.notifyLocalSelectionGeometryChanged()
        return true
    }

    deinit {
        let finalLifecycle = lifecycle
        assert(finalLifecycle == .closed, "TerminalPaneRenderer deinit without close()")
    }
}
