import Foundation
import GhosttyKit
import UIKit

/// MainActor owner of one control attachment and one retained renderer surface
/// for every live pane. Active-window visibility and focus are projections of
/// authoritative tmux topology, drawn only while the root shows the session.
@MainActor
final class TmuxTerminalSession: ObservableObject {
    @Published private(set) var state: TmuxSessionController.SessionState = .detached(nil)
    @Published private(set) var topology: TmuxSessionController.TopologySnapshot?
    @Published private(set) var livePaneIDs: Set<TmuxPaneID> = []
    @Published private(set) var lastFailedRequest: TmuxSessionController.Request?
    @Published private(set) var transportFailure: TerminalDisconnectReason?
    @Published private(set) var viewportMeasurement: GhosttyTerminalViewportMeasurement?
    /// The tmux server the link attached to, once it has, when the transport could say which.
    @Published private(set) var serverIdentity: TmuxServerIdentity?

    private let app: ghostty_app_t
    private(set) var controller: TmuxSessionController!
    /// A tmux subscription's new value, by name: the config monitor's push in place of its poll.
    var onSubscriptionChanged: ((String, String) -> Void)?
    /// tmux said a session on the server was made or killed.
    var onSessionsChanged: (() -> Void)?
    /// Enter went to a pane.
    var onEnterSent: ((TmuxPaneID) -> Void)?
    /// A pane's scroll route changed: it may have gone to or left its alternate screen.
    var onPaneScrollRouteChange: ((TmuxPaneID, GhosttySurfaceScrollRoute) -> Void)?
    /// tmux paused a pane and dropped its output until the recapture.
    var onPanePaused: ((TmuxPaneID) -> Void)?
    private let link: TmuxSessionLink
    private let baseSurfaceConfig: () -> ghostty_terminal_surface_config_s
    private let paneViewTheme: () -> TerminalTheme
    /// The tmux path set in Edit Server, nil for Automatic: what a tmux that can't run says depends on it.
    private let tmuxPath: String?
    private var hasBeenReady = false
    /// The link started without the server's identity, which the launch script prints only for a session that
    /// exists: one it creates is asked for it once attached (`askTmuxForServerIdentity`).
    private var linkStartedWithoutServerIdentity = false
    private var askedTmuxForServerIdentity = false

    typealias PaneSurfaceCreator = @MainActor (
        TerminalPaneRenderer.Setup,
        TmuxSessionController,
        TmuxSessionController.RetainedPaneTerminal,
        @escaping @MainActor (TmuxPaneID) -> Void,
        @escaping @MainActor (Result<TmuxPaneSurface, TerminalPaneRenderer.CreateError>) -> Void
    ) -> Void
    private let createPaneSurface: PaneSurfaceCreator

    @Published private(set) var surfacesByPaneID: [TmuxPaneID: TmuxPaneSurface] = [:]
    /// Previews are captured one at a time: the generation tells a capture it was ended, and the
    /// awaited pane is the one whose frame it waits for.
    private var pickerPreviewCapture: (generation: Int, awaitedPaneID: TmuxPaneID?) = (0, nil)
    private var pendingTerminalsByPaneID: [
        TmuxPaneID: TmuxSessionController.RetainedPaneTerminal
    ] = [:]
    private var creatingPaneIDs: Set<TmuxPaneID> = []
    private var presentationFailures: [TmuxPaneID: TerminalDisconnectReason] = [:]
    // Also invalidates the screen when an unselected pane changes presentation.
    @Published private(set) var presentationRevision: UInt64 = 0

    func presentation(for paneID: TmuxPaneID?) -> TerminalPanePresentation {
        guard let paneID else { return .pending }
        if let failure = presentationFailures[paneID] { return .failed(failure) }
        guard livePaneIDs.contains(paneID) else { return .pending }
        return surfacesByPaneID[paneID]?.renderer.presentation ?? .pending
    }

    /// Whether one of the session's panes has drawn a frame, so the screen has shown the session.
    var hasDrawnAPane: Bool {
        surfacesByPaneID.values.contains { $0.renderer.hasDrawn }
    }

    private func presentationDidChange() {
        presentationRevision &+= 1
    }

    private func failPresentation(_ paneID: TmuxPaneID, _ cause: String, message: String, error: (any Error)? = nil) {
        guard !isShutDown, topology?.panes.contains(where: { $0.id == paneID }) == true else { return }
        VoiceMuxLog.error(.terminal, "pane.presentationFailed", ["pane": "pane=\(paneID)", "cause": cause], error: error)
        presentationFailures[paneID] = TerminalDisconnectReason(kind: .runtime, message: message)
        presentationDidChange()
    }
    private var isAppActive = true
    /// See `keepPresentingForKeptScreen()`.
    private var isKeepingPresentation = false
    /// Whether the root shows this session. A session that isn't shown stays attached and keeps its
    /// terminals current; it only stops drawing.
    private(set) var isSelected = true
    private var shownUpdate: Task<Void, Never>?
    private var didStartLink = false
    private var linkIsActive = false
    private var isShutDown = false
    private var shutdownDrainContinuation: CheckedContinuation<Void, Never>?
    /// Renderers whose surfaces aren't freed yet. Ghostty requires the app to outlive every surface,
    /// so a shutdown returns, and its owner frees the app, only once this is back to zero.
    private var closingRenderers = 0
    /// Each pane's size as last logged, so a resize logs once.
    private var loggedPaneSizes: [TmuxPaneID: PaneSizeLog] = [:]
    /// The pane focused when the last switch was logged.
    private var loggedFocusedPaneID: TmuxPaneID?
    /// The client size tmux was last given: at the attach, then by `noteClientSizeSent`.
    private var sentClientSize: TmuxSessionController.ClientSize?
    /// The size policy of the client size the app sends tmux, which says whether tmux's screen is the tall one.
    private var clientSizePolicy: TmuxClientSizePolicy?
    /// When the app last sent tmux a new client size (`noteClientSizeSent`), which a resize hold's log counts from.
    private var clientSizeSentAt: ContinuousClock.Instant?
    /// When the synchronized update that is ending each pane's hold ended (`handlePaneRenderHoldEnded`).
    private var synchronizedUpdateEndedAt: [TmuxPaneID: ContinuousClock.Instant] = [:]
    private(set) var bottomOverscanObserver: NSObjectProtocol?
    private(set) var topOverscanObserver: NSObjectProtocol?
    private var memoryWarningObserver: NSObjectProtocol?
    private var closesDrainedContinuation: CheckedContinuation<Void, Never>?
    /// What waits for the screen to fit (`whenFitted`), each called once it does.
    private var fitWaiters: [() -> Void] = []

    private final class Relay: @unchecked Sendable {
        weak var target: TmuxTerminalSession?
    }

    init(
        app: ghostty_app_t,
        transport: any TmuxControlTransport,
        baseSurfaceConfig: @escaping () -> ghostty_terminal_surface_config_s,
        paneViewTheme: @escaping () -> TerminalTheme,
        tmuxPath: String? = nil,
        zoomOwner: TmuxZoomOwner? = nil,
        kittyImageSource: TmuxSessionController? = nil,
        kittyImageKeeping: TmuxSessionController.KittyImageKeeping? = nil,
        createPaneSurface: @escaping PaneSurfaceCreator = {
            TmuxPaneSurface.create(setup: $0, controller: $1, terminal: $2, onRendererFailure: $3, completion: $4)
        }
    ) {
        self.app = app
        self.baseSurfaceConfig = baseSurfaceConfig
        self.paneViewTheme = paneViewTheme
        self.tmuxPath = tmuxPath
        self.createPaneSurface = createPaneSurface

        let relay = Relay()
        let controller = TmuxSessionController(callbacks: TmuxSessionController.Callbacks(
            onState: { state in
                MainActor.assumeIsolated { relay.target?.handleState(state) }
            },
            onTopology: { topology in
                MainActor.assumeIsolated { relay.target?.handleTopology(topology) }
            },
            onPaneRemoved: { paneID in
                MainActor.assumeIsolated { relay.target?.handlePaneRemoved(paneID) }
            },
            onPaneTerminal: { terminal in
                MainActor.assumeIsolated { relay.target?.handlePaneTerminal(terminal) }
            },
            onPaneCleared: { paneID, scannedAt in
                MainActor.assumeIsolated { relay.target?.handlePaneCleared(paneID, scannedAt: scannedAt) }
            },
            onPaneClearedOnAlternateScreen: { paneID in
                MainActor.assumeIsolated {
                    relay.target?.surfacesByPaneID[paneID]?.renderer.managedSurface?.noteFullScreenClear()
                }
            },
            onPaneRepaintReachedBottom: { paneID in
                MainActor.assumeIsolated {
                    relay.target?.surfacesByPaneID[paneID]?.renderer.managedSurface?.noteFullScreenRepaintDrawn()
                }
            },
            onPanePaused: { paneID in
                MainActor.assumeIsolated { relay.target?.handlePanePaused(paneID) }
            },
            onPaneContinued: { paneID in
                MainActor.assumeIsolated { relay.target?.surfacesByPaneID[paneID]?.renderer.notePaneContinued() }
            },
            onPaneSwitchOutput: { paneID in
                MainActor.assumeIsolated { relay.target?.surfacesByPaneID[paneID]?.renderer.noteProgramOutput() }
            },
            onPaneRenderHoldTimedOut: { paneID, endedAt, blockBegan in
                MainActor.assumeIsolated {
                    relay.target?.handlePaneRenderHoldTimedOut(paneID, endedAt: endedAt, blockBegan: blockBegan)
                }
            },
            onPaneRenderHoldEnded: { paneID, endedAt in
                MainActor.assumeIsolated { relay.target?.handlePaneRenderHoldEnded(paneID, endedAt: endedAt) }
            },
            onActivePaneChanged: { paneID in
                MainActor.assumeIsolated { relay.target?.handleActivePaneChanged(paneID) }
            },
            onPaneSurfaceFailed: { paneID, failedSurface in
                MainActor.assumeIsolated {
                    relay.target?.handlePaneSurfaceFailure(paneID, failedSurface: failedSurface)
                }
            },
            onRequestFailed: { request in
                MainActor.assumeIsolated { relay.target?.handleRequestFailed(request) }
            },
            onSubscriptionChanged: { name, value in
                MainActor.assumeIsolated { relay.target?.onSubscriptionChanged?(name, value) }
            },
            onEnterSent: { paneID in
                MainActor.assumeIsolated { relay.target?.onEnterSent?(paneID) }
            },
            onSessionsChanged: {
                MainActor.assumeIsolated { relay.target?.onSessionsChanged?() }
            }
        ), zoomOwner: zoomOwner, kittyImageSource: kittyImageSource, kittyImageKeeping: kittyImageKeeping)
        self.controller = controller
        self.link = TmuxSessionLink(controller: controller, transport: transport)
        relay.target = self
        bottomOverscanObserver = NotificationCenter.default.addObserver(
            forName: TerminalBottomOverscan.didChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { relay.target?.reconcileSurfaceDisplayMetrics() }
        }
        topOverscanObserver = NotificationCenter.default.addObserver(
            forName: TerminalTopOverscan.didChange, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { relay.target?.reconcileSurfaceDisplayMetrics() }
        }
        // The frames hidden full-screen panes keep for a switch back are a screen's pixels each: memory runs short,
        // they go.
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { relay.target?.dropKeptFrames() }
        }
    }

    // MARK: Connection

    func connect(viewport: TmuxControlViewport?) {
        guard !isShutDown, !didStartLink, let viewport else { return }
        didStartLink = true
        sentClientSize = .init(cols: UInt32(viewport.columns), rows: UInt32(viewport.rows))
        linkIsActive = true
        transportFailure = nil
        let link = self.link
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let server = try await link.start(viewport: viewport)
                await self?.linkStarted(link: link, server: server)
            } catch {
                await self?.connectFailed(link: link, error: error)
            }
        }
    }

    private func linkStarted(link started: TmuxSessionLink, server: TmuxServerIdentity?) {
        guard !isShutDown, link === started else { return }
        guard let server else {
            linkStartedWithoutServerIdentity = true
            askTmuxForServerIdentity()
            return
        }
        serverIdentity = server
    }

    /// Asks tmux which server and session this is, once, when the launch script didn't say and the session is
    /// attached: the reply is the line the script prints for a session that exists, so a later attach to this one
    /// gives the same identity, and the composer's drafts kept under it come back. A reply that doesn't parse (a
    /// tmux without the formats) leaves none.
    private func askTmuxForServerIdentity() {
        guard linkStartedWithoutServerIdentity, !askedTmuxForServerIdentity, serverIdentity == nil,
              case .ready = state, let controller
        else { return }
        askedTmuxForServerIdentity = true
        Task { [weak self] in
            let reply = try? await controller.run(TmuxServerIdentity.queryCommand)
            let server = reply.flatMap { TmuxServerIdentity(line: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            VoiceMuxLog.info(.tmux, "serverIdentity.queried", ["found": server == nil ? 0 : 1])
            guard let self, !self.isShutDown, self.serverIdentity == nil, let server else { return }
            self.serverIdentity = server
        }
    }

    private func connectFailed(link failed: TmuxSessionLink, error: any Error) async {
        await failed.stop()
        guard !isShutDown, link === failed, linkIsActive else { return }
        linkIsActive = false
        transportFailure = GhosttyTerminalDisconnectReasonClassifier.tmuxStartFailure(error, tmuxPath: tmuxPath)
        state = .detached(nil)
    }

    func disconnect() async {
        guard linkIsActive else { return }
        linkIsActive = false
        await link.stop()
        controller.attachmentStopped()
    }

    func invalidateInactiveTransportOnForeground(
        willInvalidate: (TerminalDisconnectReason) -> Void
    ) async -> TerminalDisconnectReason? {
        guard linkIsActive else { return nil }
        guard let isActive = await link.controlChannelIsActive(), !isActive else { return nil }
        guard linkIsActive, !isShutDown else { return nil }
        let reason = GhosttyTerminalDisconnectReasonClassifier.foregroundMissingHost()
        willInvalidate(reason)
        await link.invalidateTransport()
        return reason
    }

    func shutdown() async {
        guard !isShutDown else { return }
        isShutDown = true
        fitWaiters = []
        for observer in [bottomOverscanObserver, topOverscanObserver, memoryWarningObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        bottomOverscanObserver = nil
        topOverscanObserver = nil
        memoryWarningObserver = nil
        livePaneIDs.removeAll()
        pendingTerminalsByPaneID.removeAll()

        if !creatingPaneIDs.isEmpty {
            await withCheckedContinuation { shutdownDrainContinuation = $0 }
        }
        for surface in surfacesByPaneID.values {
            closeRetainedSurface(surface)
        }
        if closingRenderers > 0 {
            await withCheckedContinuation { closesDrainedContinuation = $0 }
        }
        linkIsActive = false
        await link.stop()
        await withCheckedContinuation { continuation in
            controller.shutdown { continuation.resume() }
        }
    }

    private func resumeShutdownDrainIfQuiescent() {
        guard creatingPaneIDs.isEmpty, let continuation = shutdownDrainContinuation else { return }
        shutdownDrainContinuation = nil
        continuation.resume()
    }

    // MARK: Native callbacks

    private func handleState(_ newState: TmuxSessionController.SessionState) {
        if case .ready = newState {
            hasBeenReady = true
        }
        // tmux refuses an attach to a session it doesn't have before the session ever shows ("can't find
        // session", or "no sessions" with no server); the control client reads that refusal as a failure.
        if case .detached(.channelAborted) = newState, !hasBeenReady {
            applyState(.detached(.sessionEnded))
            return
        }
        applyState(newState)
    }

    private func applyState(_ newState: TmuxSessionController.SessionState) {
        state = newState
        switch newState {
        case .detached, .closed:
            reconcilePresentationActivity()
            linkIsActive = false
            Task { await link.stop() }
        case .ready:
            reconcilePresentationActivity()
            askTmuxForServerIdentity()
        case .attaching, .syncing:
            break
        }
    }

    func handleTopology(_ snapshot: TmuxSessionController.TopologySnapshot) {
        topology = snapshot
        let paneIDs = Set(snapshot.panes.map(\.id))
        livePaneIDs = Set(snapshot.panes.lazy.filter { $0.phase == .live }.map(\.id))
        pendingTerminalsByPaneID = pendingTerminalsByPaneID.filter { paneIDs.contains($0.key) }
        presentationFailures = presentationFailures.filter { paneIDs.contains($0.key) }
        reconcileSurfaceDisplayMetrics()
        for paneID in pendingTerminalsByPaneID.keys.sorted() {
            createSurfaceIfPossible(paneID: paneID)
        }
        reconcilePresentationActivity()
        notifyFitWaitersIfFitted()
    }

    private func handlePaneRemoved(_ paneID: TmuxPaneID) {
        loggedPaneSizes.removeValue(forKey: paneID)
        livePaneIDs.remove(paneID)
        pendingTerminalsByPaneID.removeValue(forKey: paneID)
        presentationFailures.removeValue(forKey: paneID)
        synchronizedUpdateEndedAt.removeValue(forKey: paneID)
        presentationDidChange()
        guard let surface = surfacesByPaneID[paneID] else { return }
        closeRetainedSurface(surface)
    }

    private func handlePaneTerminal(
        _ terminal: TmuxSessionController.RetainedPaneTerminal
    ) {
        let paneID = terminal.paneID
        guard !isShutDown, presentationFailures[paneID] == nil,
              topology?.panes.contains(where: { $0.id == paneID }) == true
        else { return }

        // The retained terminal handoff is the native client's live boundary.
        // Hydration completion does not emit a second topology snapshot, so a
        // pane first reported as hydrating must become capture-eligible here.
        markPaneLiveAfterTerminalHandoff(paneID)

        guard
              surfacesByPaneID[paneID] == nil,
              pendingTerminalsByPaneID[paneID] == nil
        else { return }
        pendingTerminalsByPaneID[paneID] = terminal
        createSurfaceIfPossible(paneID: paneID)
    }

    private func markPaneLiveAfterTerminalHandoff(_ paneID: TmuxPaneID) {
        livePaneIDs.insert(paneID)
    }

    /// tmux paused the pane; its recapture follows and can rewrite its history in place.
    private func handlePanePaused(_ paneID: TmuxPaneID) {
        guard !isShutDown else { return }
        onPanePaused?(paneID)
        guard let surface = surfacesByPaneID[paneID] else { return }
        surface.renderer.notePanePaused()
    }

    /// The pane's output cleared its screen and history, about to be reprinted: a pane on screen holds its frame.
    /// The log gives how late the clear reached main, to tune `GhosttyRedrawSettle.clearHopLimit`.
    private func handlePaneCleared(_ paneID: TmuxPaneID, scannedAt: ContinuousClock.Instant) {
        guard !isShutDown, let surface = surfacesByPaneID[paneID] else { return }
        let now = ContinuousClock.now
        let outcome = surface.renderer.noteCleared(scannedAt: scannedAt, now: now)
        VoiceMuxLog.debug(.terminal, "pane.cleared", [
            "pane": "\(paneID)",
            "held": outcome == .held,
            "reason": outcome.rawValue,
            "late_ms": String(format: "%.1f", (now - scannedAt) / .milliseconds(1)),
        ])
    }

    /// The pane's synchronized output ran past the controller's timeout, which ended it: a pane on screen holds its
    /// frame over the rest of the update, as for a clear. The log gives how late the timeout reached main.
    private func handlePaneRenderHoldTimedOut(
        _ paneID: TmuxPaneID,
        endedAt: ContinuousClock.Instant,
        blockBegan: ContinuousClock.Instant
    ) {
        guard !isShutDown, let surface = surfacesByPaneID[paneID] else { return }
        let now = ContinuousClock.now
        let outcome = surface.renderer.noteRenderHoldTimedOut(endedAt: endedAt, blockBegan: blockBegan, now: now)
        VoiceMuxLog.debug(.terminal, "pane.renderHoldTimedOut", [
            "pane": "\(paneID)",
            "held": outcome == .held || outcome == .extended,
            "reason": outcome.rawValue,
            "late_ms": String(format: "%.1f", (now - endedAt) / .milliseconds(1)),
            "block_ms": String(format: "%.1f", (now - blockBegan) / .milliseconds(1)),
        ])
    }

    /// The pane's program ended a synchronized update at `endedAt`, as the controller fed it: a hold over its
    /// reprint ends soon after, and its `redraw.settled` gives the time from that end to the release.
    private func handlePaneRenderHoldEnded(_ paneID: TmuxPaneID, endedAt: ContinuousClock.Instant) {
        guard !isShutDown, surfacesByPaneID[paneID]?.renderer.noteSynchronizedUpdateEnded() == true else { return }
        synchronizedUpdateEndedAt[paneID] = endedAt
    }

    private func handleActivePaneChanged(_ paneID: TmuxPaneID) {
        surfacesByPaneID[paneID]?.renderer.terminalDidChange()
    }

    private func handleRendererFailure(_ paneID: TmuxPaneID) {
        guard !isShutDown else { return }
        if case .failed = presentation(for: paneID) { return }
        guard let surface = surfacesByPaneID[paneID] else {
            failPresentation(paneID, "pane_not_initialized", message: "Terminal pane could not be initialized. Reconnect to try again.")
            return
        }
        guard let topology,
              let metrics = presentationMetrics(for: paneID, in: topology)
        else {
            surface.renderer.failPresentation(.rendererUnavailable, message: "Terminal renderer is unavailable. Reconnect to try again.")
            return
        }
        surface.renderer.replaceRenderer(
            baseConfig: baseSurfaceConfig(),
            metrics: metrics,
            theme: paneViewTheme()
        ) { [weak self, weak surface] result in
            guard let self else { return }
            switch result {
            case .replaced:
                if let surface,
                   surfacesByPaneID[paneID] === surface {
                    self.reconcilePresentationActivity()
                }
            case .busy:
                break
            case .failed:
                GhosttyRuntimeTrace.diagnostics(
                    "tmuxPane.rendererReplacement failed pane=\(paneID)"
                )
            }
        }
    }

    private func handlePaneSurfaceFailure(
        _ paneID: TmuxPaneID,
        failedSurface: TmuxSessionController.TerminalSurfaceHandle?
    ) {
        guard !isShutDown else { return }
        guard let failedSurface else {
            failPresentation(paneID, "pane_not_initialized", message: "Terminal pane could not be initialized. Reconnect to try again.")
            return
        }
        guard let surface = surfacesByPaneID[paneID],
              surface.renderer.rawSurface == failedSurface.value
        else { return }
        surface.renderer.reportRendererFailure()
    }

    private func handleRequestFailed(_ request: TmuxSessionController.Request) {
        lastFailedRequest = request
    }

    // MARK: Viewport and surface creation

    /// The app sent tmux a client size: when it is a new one, the focused pane holds its frame over the reprint
    /// from now (`TerminalPaneRenderer.noteClientSizeSent`). A claim of the active viewport at the size tmux has
    /// resizes nothing, so it holds nothing.
    func noteClientSizeSent(_ size: TmuxSessionController.ClientSize, at sentAt: ContinuousClock.Instant = .now) {
        guard !isShutDown, size != sentClientSize else { return }
        sentClientSize = size
        clientSizeSentAt = sentAt
        for surface in surfacesByPaneID.values {
            surface.renderer.noteClientSizeSent(at: sentAt)
        }
        notifyFitWaitersIfFitted()
    }

    /// Why the window on screen isn't at this client's width and drawn there yet, or nil once it is.
    var pendingFit: TmuxScreenFit? {
        guard let topology, let windowID = topology.activeWindowID,
              let window = topology.windows.first(where: { $0.id == windowID })
        else { return nil }
        let isRedrawing = topology.panes.contains { pane in
            pane.windowID == windowID && surfacesByPaneID[pane.id]?.renderer.isHoldingRedraw == true
        }
        return TmuxScreenFit.pending(
            windowColumns: window.width, clientColumns: sentClientSize?.cols, isRedrawing: isRedrawing
        )
    }

    /// Calls `fitted` once the window on screen fits (`pendingFit`), and returns why it doesn't yet; when it fits
    /// now, returns nil and calls nothing.
    func whenFitted(_ fitted: @escaping () -> Void) -> TmuxScreenFit? {
        guard !isShutDown, let pending = pendingFit else { return nil }
        fitWaiters.append(fitted)
        return pending
    }

    private func notifyFitWaitersIfFitted() {
        guard !fitWaiters.isEmpty, pendingFit == nil else { return }
        let waiters = fitWaiters
        fitWaiters = []
        waiters.forEach { $0() }
    }

    /// The screen model chose the client size by `policy`: each pane's size log says whether it is tall.
    func noteClientSizePolicy(_ policy: TmuxClientSizePolicy) {
        clientSizePolicy = policy
    }

    func updateViewportMeasurement(_ measurement: GhosttyTerminalViewportMeasurement) {
        guard measurement != viewportMeasurement else { return }
        viewportMeasurement = measurement
        reconcileSurfaceDisplayMetrics()
        for paneID in pendingTerminalsByPaneID.keys.sorted() {
            createSurfaceIfPossible(paneID: paneID)
        }
        reconcilePresentationActivity()
    }

    private func createSurfaceIfPossible(paneID: TmuxPaneID) {
        guard !isShutDown,
              let topology,
              let metrics = presentationMetrics(for: paneID, in: topology),
              presentationFailures[paneID] == nil,
              let terminal = pendingTerminalsByPaneID[paneID],
              surfacesByPaneID[paneID] == nil,
              creatingPaneIDs.insert(paneID).inserted
        else { return }

        createPaneSurface(
            TerminalPaneRenderer.Setup(
                app: app, baseConfig: baseSurfaceConfig(), metrics: metrics, theme: paneViewTheme()
            ),
            controller,
            terminal,
            { [weak self] paneID in self?.handleRendererFailure(paneID) }
        ) { [weak self] result in
            guard let self else {
                if case .success(let surface) = result { surface.renderer.close() }
                return
            }
            creatingPaneIDs.remove(paneID)
            // The terminal stays pending until its renderer's creation and
            // registration finish, whatever the result.
            pendingTerminalsByPaneID.removeValue(forKey: paneID)
            switch result {
            case .failure(let error):
                failPresentation(
                    paneID, "renderer_not_created", message: "Terminal renderer could not be created. Reconnect to try again.",
                    error: error
                )
                GhosttyRuntimeTrace.diagnostics(
                    "tmuxPane.createFailed pane=\(paneID) error=\(String(describing: error))"
                )
            case .success(let surface):
                guard !isShutDown,
                      self.topology?.panes.contains(where: { $0.id == paneID }) == true
                else {
                    close(surface.renderer)
                    resumeShutdownDrainIfQuiescent()
                    return
                }
                surface.renderer.onPresentationChange = { [weak self] in self?.presentationDidChange() }
                surface.renderer.onScrollRouteChange = { [weak self] route in
                    self?.onPaneScrollRouteChange?(paneID, route)
                }
                surface.renderer.onRedrawSettled = { [weak self] summary in
                    // From the last client size sent to a resize hold's start: 0 when the send started it,
                    // more when only tmux's layout change did.
                    let fromSend: Int? = {
                        guard summary.cause == .resize, let sent = self?.clientSizeSentAt else { return nil }
                        return Int((summary.start - sent) / .milliseconds(1))
                    }()
                    // From the synchronized update's end, as its last byte was fed, to a `synced` hold's release: the
                    // held frame is let go then and crossfades into the live screen, so the fade comes after this.
                    let fromSyncEnd: Int? = {
                        guard let ended = self?.synchronizedUpdateEndedAt.removeValue(forKey: paneID),
                              summary.ending == .synced
                        else { return nil }
                        return Int((ContinuousClock.now - ended) / .milliseconds(1))
                    }()
                    VoiceMuxLog.info(.terminal, "redraw.settled", [
                        "pane": "\(paneID)",
                        "cause": summary.cause.rawValue,
                        "ended": summary.ending.rawValue,
                        "duration_ms": Int(summary.duration / .milliseconds(1)),
                        "outputs": summary.outputs,
                        "first_output_ms": summary.firstOutput.map { "\(Int($0 / .milliseconds(1)))" } ?? "none",
                        "from_send_ms": fromSend.map { "\($0)" } ?? "none",
                        "from_sync_end_ms": fromSyncEnd.map { "\($0)" } ?? "none",
                        "frame": summary.heldFrame.rawValue,
                    ])
                    self?.notifyFitWaitersIfFitted()
                }
                surfacesByPaneID[paneID] = surface
                // Registration crosses the writer queue. Geometry and settings
                // may have changed while this renderer was being admitted.
                if let failure = presentationFailures.removeValue(forKey: paneID) {
                    surface.renderer.failPresentation(.failedWhileRegistering, message: failure.message)
                } else {
                    applyCurrentPresentationConfiguration(to: surface)
                }
                surface.renderer.setSceneActive(isAppActive)
                reconcilePresentationActivity()
            }
            resumeShutdownDrainIfQuiescent()
        }
    }

    private func applyCurrentPresentationConfiguration(to surface: TmuxPaneSurface) {
        let failure = "Terminal renderer could not apply its current configuration. Reconnect to try again."
        guard let topology,
              let geometry = presentationGeometry(for: surface.paneID, in: topology),
              surface.renderer.applyTerminalConfiguration(theme: paneViewTheme())
        else {
            surface.renderer.failPresentation(.configuration, message: failure)
            return
        }
        surface.renderer.noteTmuxSize(columns: geometry.tmuxColumns, rows: geometry.tmuxRows)
        guard surface.renderer.updateDisplay(metrics: geometry.metrics) else {
            surface.renderer.failPresentation(.configuration, message: failure)
            return
        }
        logSize(of: surface, geometry: geometry)
    }

    private func dropKeptFrames() {
        for surface in surfacesByPaneID.values { surface.renderer.managedSurface?.dropKeptFrames() }
    }

    private func reconcileSurfaceDisplayMetrics() {
        guard let topology else { return }
        for (paneID, surface) in surfacesByPaneID {
            guard let geometry = presentationGeometry(for: paneID, in: topology) else {
                continue
            }
            surface.renderer.noteTmuxSize(columns: geometry.tmuxColumns, rows: geometry.tmuxRows)
            if surface.renderer.updateDisplay(metrics: geometry.metrics) {
                logSize(of: surface, geometry: geometry)
            }
        }
    }

    /// What a pane's surface is sized from: tmux's size for it (the window's, for the zoomed pane) and the
    /// overscan rows drawn under the bars.
    private struct PaneGeometry {
        let metrics: GhosttySurfaceDisplayMetrics
        let tmuxColumns: UInt32
        let tmuxRows: UInt32
        let overscanRows: UInt32
    }

    private struct PaneSizeLog: Equatable {
        let columns: UInt16
        let rows: UInt16
        let widthPx: UInt32
        let heightPx: UInt32
        let tmuxColumns: UInt32
        let tmuxRows: UInt32
    }

    /// Logs a pane's surface size against tmux's whenever either changes. A mismatch means the terminal
    /// draws a grid tmux isn't writing for, which duplicates or drops rows in a redraw.
    private func logSize(of surface: TmuxPaneSurface, geometry: PaneGeometry) {
        guard let size = surface.renderer.surfaceSize() else { return }
        let logged = PaneSizeLog(
            columns: size.columns, rows: size.rows, widthPx: size.width_px, heightPx: size.height_px,
            tmuxColumns: geometry.tmuxColumns, tmuxRows: geometry.tmuxRows
        )
        guard loggedPaneSizes[surface.paneID] != logged else { return }
        loggedPaneSizes[surface.paneID] = logged
        let mismatch = UInt32(size.columns) != geometry.tmuxColumns
            || UInt32(size.rows) != geometry.tmuxRows + geometry.overscanRows
        VoiceMuxLog.info(.terminal, "pane.resized", [
            "pane": "\(surface.paneID)",
            "surface_cells": "\(size.columns)x\(size.rows)",
            "surface_px": "\(size.width_px)x\(size.height_px)",
            "tmux_cells": "\(geometry.tmuxColumns)x\(geometry.tmuxRows)",
            "overscan_rows": geometry.overscanRows,
            "mismatch": mismatch,
            "tall": clientSizePolicy?.isTall ?? false,
            "factor": clientSizePolicy?.factor ?? 1,
        ])
    }

    private func presentationMetrics(
        for paneID: TmuxPaneID,
        in topology: TmuxSessionController.TopologySnapshot
    ) -> GhosttySurfaceDisplayMetrics? {
        presentationGeometry(for: paneID, in: topology)?.metrics
    }

    private func presentationGeometry(
        for paneID: TmuxPaneID,
        in topology: TmuxSessionController.TopologySnapshot
    ) -> PaneGeometry? {
        guard let viewportMeasurement,
              let pane = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == pane.windowID })
        else { return nil }
        let isVisibleZoomPane = window.zoomed && window.activePaneID == paneID
        let rows = isVisibleZoomPane ? window.height : pane.height
        let overscan = bottomOverscanRows(
            reachesBottom: isVisibleZoomPane || pane.y + pane.height >= window.height
        )
        let topOverscan = topOverscanRows(reachesTop: isVisibleZoomPane || pane.y == 0)
        surfacesByPaneID[paneID]?.renderer.bottomOverscanRows = overscan
        surfacesByPaneID[paneID]?.renderer.topOverscanRows = topOverscan
        let columns = isVisibleZoomPane ? window.width : pane.width
        let overscanRows = UInt32(overscan) + UInt32(topOverscan)
        guard let metrics = viewportMeasurement.displayMetrics(columns: columns, rows: rows + overscanRows) else {
            return nil
        }
        return PaneGeometry(metrics: metrics, tmuxColumns: columns, tmuxRows: rows, overscanRows: overscanRows)
    }

    /// A pane on the window's bottom edge draws under the toolbar (`TerminalBottomOverscan`).
    private func bottomOverscanRows(reachesBottom: Bool) -> UInt16 {
        guard reachesBottom, let cell = viewportMeasurement?.cellMetrics, cell.contentScale > 0 else { return 0 }
        return TerminalBottomOverscan.rows(cellHeight: CGFloat(cell.pixelHeight) / CGFloat(cell.contentScale))
    }

    /// A pane on the window's top edge draws under the top bars (`TerminalTopOverscan`).
    private func topOverscanRows(reachesTop: Bool) -> UInt16 {
        guard reachesTop, let cell = viewportMeasurement?.cellMetrics, cell.contentScale > 0 else { return 0 }
        return TerminalTopOverscan.rows(
            cellHeight: CGFloat(cell.pixelHeight) / CGFloat(cell.contentScale), scale: CGFloat(cell.contentScale)
        )
    }

    /// Runs one raw tmux command (not a shell command typed into a pane) and
    /// returns tmux's reply body.
    func runTmuxCommand(_ command: String) async throws -> String {
        try await link.controller.run(command)
    }

    func capturePane(_ paneID: TmuxPaneID, lines: Int) async throws -> TmuxPaneText {
        try await link.controller.capturePane(paneID, lines: lines)
    }

    func killSession(named name: String) async throws {
        try await link.controller.killSession(named: name)
    }

    func renameSession(to name: String) async throws -> String {
        try await link.controller.renameSession(to: name)
    }

    func otherClientNames() async throws -> [String] {
        try await link.controller.otherClientNames()
    }

    func detachClient(named name: String) async throws {
        try await link.controller.detachClient(named: name)
    }

    func windowIndexes() async throws -> [TmuxWindowID: Int] {
        try await link.controller.windowIndexes()
    }

    func paneCurrentCommand(for paneID: TmuxPaneID) async throws -> String {
        try await link.controller.paneCurrentCommand(for: paneID)
    }

    func currentSessionID() async throws -> String {
        try await link.controller.currentSessionID()
    }

    // MARK: Composite presentation

    /// Before a pane's window is shown: a picker frame still pending must not complete into the
    /// window's presentation.
    func prepareForPaneSelection(paneID: TmuxPaneID) {
        guard !isShutDown else { return }
        cancelPickerPreview()
    }

    /// The preview of the window `paneID` is the active pane of: the window's rows around that pane's
    /// cursor, with every pane that has a part in them. The other panes are best-effort; without the
    /// active one there is no preview. A capture ends the one before it.
    func capturePickerPreview(
        paneID: TmuxPaneID,
        budget: GhosttyPanePreviewSession.PixelBudget
    ) async -> GhosttyPanePreviewSession.Preview? {
        cancelPickerPreview()
        let generation = pickerPreviewCapture.generation
        // A window whose panes change while they are captured is captured once more, as it then is.
        for _ in 0..<2 {
            guard let window = pickerPreviewWindow(activePaneID: paneID) else { return nil }
            let preview = await capturePickerPreview(
                of: window, activePaneID: paneID, budget: budget, generation: generation
            )
            guard generation == pickerPreviewCapture.generation else { return nil }
            if pickerPreviewWindow(activePaneID: paneID) == window { return preview }
        }
        return nil
    }

    /// Ends the running preview capture, whichever pane's frame it waits for.
    func cancelPickerPreview() {
        pickerPreviewCapture.generation += 1
        guard let paneID = pickerPreviewCapture.awaitedPaneID else { return }
        pickerPreviewCapture.awaitedPaneID = nil
        surfacesByPaneID[paneID]?.renderer.cancelPickerCaptureForPresentation()
    }

    private struct PickerPreviewWindow: Equatable {
        let grid: GhosttyTerminalGridSize
        let panes: [PanePreviewLayout.WindowPane<TmuxPaneID>]
    }

    /// The window `paneID` is the active pane of, as its preview shows it.
    private func pickerPreviewWindow(activePaneID paneID: TmuxPaneID) -> PickerPreviewWindow? {
        guard !isShutDown,
              state == .ready,
              livePaneIDs.contains(paneID),
              let topology,
              let active = topology.panes.first(where: { $0.id == paneID }),
              let window = topology.windows.first(where: { $0.id == active.windowID })
        else { return nil }
        // A zoomed window shows its active pane alone, at the window's size.
        let panes: [PanePreviewLayout.WindowPane<TmuxPaneID>] = window.zoomed && window.activePaneID == paneID
            ? [.init(id: paneID, frame: .init(x: 0, y: 0, columns: window.width, rows: window.height))]
            : topology.panes.filter { $0.windowID == window.id }.map {
                .init(id: $0.id, frame: .init(x: $0.x, y: $0.y, columns: $0.width, rows: $0.height))
            }
        return PickerPreviewWindow(grid: .init(columns: window.width, rows: window.height), panes: panes)
    }

    private func capturePickerPreview(
        of window: PickerPreviewWindow,
        activePaneID paneID: TmuxPaneID,
        budget: GhosttyPanePreviewSession.PixelBudget,
        generation: Int
    ) async -> GhosttyPanePreviewSession.Preview? {
        guard let geometry = surfacesByPaneID[paneID]?.renderer.pickerPreviewGeometry else { return nil }
        let zoom = PanePreviewLayout.previewZoom(
            windowWidth: Int(window.grid.columns) * geometry.cellWidth,
            budget: budget
        )
        guard let plan = PanePreviewLayout.windowPreviewPlan(
            window: .init(grid: window.grid, panes: window.panes, focusedPaneID: paneID),
            cellWidth: geometry.cellWidth,
            cellHeight: geometry.cellHeight,
            cursorRowTop: geometry.cursorRowTop,
            scale: .init(budget: budget, zoom: zoom)
        ) else { return nil }

        var frames: [(frame: GhosttyIOSurfaceFrame, origin: CGPoint)] = []
        for part in plan.parts {
            guard !isShutDown, state == .ready else { return nil }
            var frame: GhosttyIOSurfaceFrame?
            if let pane = window.panes.first(where: { $0.id == part.id }),
               let surface = surfacesByPaneID[part.id],
               !surface.renderer.isClosing {
                pickerPreviewCapture.awaitedPaneID = part.id
                frame = await surface.renderer.capturePickerFrame(
                    columns: pane.frame.columns,
                    rows: pane.frame.rows,
                    sourceRect: part.sourceRect
                )
                guard generation == pickerPreviewCapture.generation else { return nil }
                pickerPreviewCapture.awaitedPaneID = nil
            }
            if let frame {
                frames.append((frame, part.origin))
            } else if part.id == paneID {
                return nil
            }
        }

        // The pixels are drawn `zoom` times their size.
        let imageScale = geometry.contentScale / zoom
        func points(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x / imageScale, y: point.y / imageScale)
        }
        let size = CGSize(width: plan.size.width / imageScale, height: plan.size.height / imageScale)
        let separators = plan.separators.map {
            GhosttyPanePreviewSession.Preview.Line(start: points($0.start), end: points($0.end))
        }
        let placed = frames.map { (frame: $0.frame, origin: points($0.origin)) }
        return await Task.detached(priority: .userInitiated) {
            do {
                return GhosttyPanePreviewSession.Preview(
                    size: size,
                    panes: try placed.map {
                        .init(
                            image: UIImage(cgImage: try $0.frame.image(), scale: imageScale, orientation: .up),
                            origin: $0.origin
                        )
                    },
                    separators: separators
                )
            } catch {
                GhosttyRuntimeTrace.diagnostics(
                    "tmux.windowPreview failed pane=\(paneID) error=\(String(describing: error))"
                )
                return nil
            }
        }.value
    }

    private func reconcilePresentationActivity() {
        let activeWindow: TmuxSessionController.WindowInfo? = {
            guard !isShutDown,
                  isAppActive,
                  isSelected,
                  state == .ready || isKeepingPresentation,
                  let topology,
                  let activeWindowID = topology.activeWindowID
            else { return nil }
            return topology.windows.first(where: { $0.id == activeWindowID })
        }()

        for (paneID, surface) in surfacesByPaneID {
            let pane = topology?.panes.first(where: { $0.id == paneID })
            let isInActiveWindow = pane?.windowID == activeWindow?.id
            let isFocused = isInActiveWindow && activeWindow?.activePaneID == paneID
            let isVisible = isInActiveWindow
                && livePaneIDs.contains(paneID)
                && (activeWindow?.zoomed != true || isFocused)
            surface.renderer.setSceneActive(isAppActive)
            // Hidden while still focused, so the pane shown keeps its frame as it hides (`setPresented`).
            surface.renderer.setPresented(isVisible)
            surface.renderer.setFocused(isFocused && isVisible)
        }
        logPaneSwitch(to: activeWindow)
        presentationDidChange()
    }

    /// One line per switch of the focused pane: where from and to, and the new pane's size against tmux's.
    /// A redraw it starts logs its own `redraw.settled`.
    private func logPaneSwitch(to activeWindow: TmuxSessionController.WindowInfo?) {
        guard let focused = activeWindow?.activePaneID, focused != loggedFocusedPaneID else { return }
        let previous = loggedFocusedPaneID
        loggedFocusedPaneID = focused
        guard let previous else { return }
        let size = loggedPaneSizes[focused]
        VoiceMuxLog.info(.terminal, "pane.switched", [
            "from": "\(previous)",
            "to": "\(focused)",
            "zoomed": activeWindow?.zoomed == true,
            "surface_cells": size.map { "\($0.columns)x\($0.rows)" } ?? "none",
            "tmux_cells": size.map { "\($0.tmuxColumns)x\($0.tmuxRows)" } ?? "none",
        ])
    }

    private func closeRetainedSurface(_ surface: TmuxPaneSurface) {
        close(surface.renderer) { [weak self, weak surface] in
            guard let self, let surface else { return }
            if surfacesByPaneID[surface.paneID] === surface {
                surfacesByPaneID.removeValue(forKey: surface.paneID)
            }
        }
    }

    /// Every renderer is closed here, so a shutdown can wait for all of them; `completion` runs once
    /// the renderer's surface is freed.
    private func close(
        _ renderer: TerminalPaneRenderer,
        completion: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        closingRenderers += 1
        renderer.close { [weak self] in
            completion()
            self?.rendererClosed()
        }
    }

    private func rendererClosed() {
        closingRenderers -= 1
        guard closingRenderers == 0, let continuation = closesDrainedContinuation else { return }
        closesDrainedContinuation = nil
        continuation.resume()
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        reconcilePresentationActivity()
    }

    /// Keeps the panes on screen after the connection closes, for the last screen a reconnect keeps: Ghostty
    /// draws nothing for a surface that isn't visible, so a detached session's panes would not move when
    /// scrolled. The app being in the background still stops drawing.
    func keepPresentingForKeptScreen() {
        guard !isKeepingPresentation else { return }
        isKeepingPresentation = true
        reconcilePresentationActivity()
    }

    func setSelected(_ selected: Bool) {
        guard selected != isSelected else { return }
        isSelected = selected
        reconcilePresentationActivity()
        // The connection's keepalive follows too, each change after the one before it.
        let link = link
        shownUpdate = Task { [previous = shownUpdate] in
            await previous?.value
            await link.setServesShownSession(selected)
        }
    }

    func applyTerminalConfiguration(theme: TerminalTheme) {
        guard !isShutDown else { return }
        for surface in surfacesByPaneID.values where !surface.renderer.isClosing {
            if !surface.renderer.applyTerminalConfiguration(theme: theme) {
                surface.renderer.failPresentation(
                    .configuration, message: "Terminal renderer could not apply its current configuration. Reconnect to try again."
                )
            }
        }
    }

    #if DEBUG
    var creatingPaneIDsForTesting: Set<TmuxPaneID> { creatingPaneIDs }
    func handleStateForTesting(_ state: TmuxSessionController.SessionState) { handleState(state) }
    func handleRendererFailureForTesting(_ paneID: TmuxPaneID) { handleRendererFailure(paneID) }
    func handleRequestFailedForTesting(_ request: TmuxSessionController.Request) {
        handleRequestFailed(request)
    }
    func handlePaneRemovedForTesting(_ paneID: TmuxPaneID) { handlePaneRemoved(paneID) }
    func handlePaneTerminalForTesting(_ paneID: TmuxPaneID) {
        guard !isShutDown,
              topology?.panes.contains(where: { $0.id == paneID }) == true
        else { return }
        markPaneLiveAfterTerminalHandoff(paneID)
    }
    #endif
}

/// Why a session's window on screen isn't at this client's width and drawn there yet. A reconnect's kept screen
/// waits for it before it gives way, so the window is never seen at another client's width, or redrawing back.
enum TmuxScreenFit: String, Equatable, Sendable {
    /// Another client holds the window wider than the width this client sent.
    case wide
    /// A pane on screen still holds its frame over its redraw after a size change.
    case redrawing

    /// How long a kept screen waits for the fit before it gives way regardless.
    static let limit: Duration = .milliseconds(2500)
    /// How long the veil shown once that wait ran out stays, at most, while the window still doesn't fit.
    static let veilLimit: Duration = .seconds(4)

    static func pending(windowColumns: UInt32, clientColumns: UInt32?, isRedrawing: Bool) -> TmuxScreenFit? {
        if let clientColumns, windowColumns > clientColumns { return .wide }
        return isRedrawing ? .redrawing : nil
    }
}
