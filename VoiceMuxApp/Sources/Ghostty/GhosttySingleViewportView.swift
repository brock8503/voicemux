import GhosttyKit
import SwiftUI
import UIKit

/// What a pane's selection takes from the backend that keeps the pane's history, beyond what the pane's
/// terminal holds.
struct GhosttyTerminalSelectionSource {
    /// Reads the selection; optional menu inspection suppresses result notices.
    let readText: (_ surfaceID: UUID, _ reportResult: Bool) async -> String?
    /// Expands an automatic selection; true authorizes destination inspection. False can still leave
    /// a valid visible expansion for Copy. Refresh selection geometry regardless of the result.
    let completeLink: (UUID, CGPoint, GhosttyLongPressSelection) async -> Bool
}

/// Hosts every visible pane in the active tmux window at its authoritative
/// grid rectangle using one shared, unscaled cell metric.
struct GhosttyCompositeViewportView: View {
    let surfaceLookup: GhosttyManagedSurfaceLookup
    let projection: GhosttyTerminalViewportPresentationProjection
    let terminalTheme: TerminalTheme
    let trackpadDriver: GhosttyKeyboardCursorTrackpadDriver
    let onSurfaceTap: ((UUID, Bool) -> Void)?
    let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    let onWindowSwipe: ((GhosttyRuntimeSelectionDirection) -> Void)?
    /// A pinch on a split window: true zooms its selected pane, false shows every pane. Nil turns pinch off.
    var onPinchZoom: ((Bool) -> Void)? = nil
    /// A pinch to resize text (`TerminalSettings.pinchResizesText`), on any window at any width; set, a pinch is
    /// this and never `onPinchZoom`.
    var onTextPinch: ((GhosttyTextPinch) -> Void)? = nil
    /// A finished drag of an overview resize handle: the pane, the extent, its new size in cells. Nil hides the handles.
    var onResizePane: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)? = nil
    /// A tap on a picture in a pane: the pane and the picture. Nil leaves the tap to the terminal.
    var onImageTap: ((UUID, GhosttyTerminalImage) -> Void)? = nil
    /// Whether the terminal's keyboard is up: a tap then shows its edit menu (`GhosttyTerminalTapMenu`).
    var isTerminalKeyboardUp: (() -> Bool)?
    /// The edit menu's Paste: the clipboard into the terminal, as its keyboard's paste.
    var pasteIntoTerminal: (() -> Void)?
    let sendKeyEventToSurface: (GhosttySurfaceKeyEvent, UUID) -> Bool
    let isMouseCaptured: (UUID) -> Bool
    let submitMouseButton: ((UUID, GhosttySurfaceMouseButtonEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let selectionSource: GhosttyTerminalSelectionSource?
    /// How far the keyboard and the composer cover this screen's terminal above its bottom edge, for the panes'
    /// slide (`GhosttyTerminalCoverModel.paneCover`).
    var coverHeight: CGFloat = 0
    /// Where the wide terminal's position bar runs below the terminal's bottom edge
    /// (`GhosttyTerminalCoverModel.positionBarBottom`).
    var positionBarBottom: CGFloat = 0
    /// The terminal width setting's factor: how many screens wide the panes may lay out before they are fitted.
    var widthFactor: CGFloat = 1
    /// The screen's pan of a terminal wider than the screen; nil leaves the viewport a pan of its own, at rest.
    var horizontalPan: GhosttyTerminalHorizontalPan? = nil

    var body: some View {
        GhosttyCompositeViewportRepresentable(
            surfaceLookup: surfaceLookup,
            projection: projection,
            terminalTheme: terminalTheme,
            trackpadDriver: trackpadDriver,
            onSurfaceTap: onSurfaceTap,
            onPreviewSelection: onPreviewSelection,
            onWindowSwipe: onWindowSwipe,
            onPinchZoom: onPinchZoom,
            onTextPinch: onTextPinch,
            onResizePane: onResizePane,
            onImageTap: onImageTap,
            isTerminalKeyboardUp: isTerminalKeyboardUp,
            pasteIntoTerminal: pasteIntoTerminal,
            sendKeyEventToSurface: sendKeyEventToSurface,
            isMouseCaptured: isMouseCaptured,
            submitMouseButton: submitMouseButton,
            submitMousePosition: submitMousePosition,
            submitMouseScroll: submitMouseScroll,
            selectionSource: selectionSource,
            coverHeight: coverHeight,
            positionBarBottom: positionBarBottom,
            widthFactor: widthFactor,
            horizontalPan: horizontalPan
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct GhosttyCompositeViewportRepresentable: UIViewRepresentable {
    let surfaceLookup: GhosttyManagedSurfaceLookup
    let projection: GhosttyTerminalViewportPresentationProjection
    let terminalTheme: TerminalTheme
    let trackpadDriver: GhosttyKeyboardCursorTrackpadDriver
    let onSurfaceTap: ((UUID, Bool) -> Void)?
    let onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    let onWindowSwipe: ((GhosttyRuntimeSelectionDirection) -> Void)?
    /// A pinch on a split window: true zooms its selected pane, false shows every pane. Nil turns pinch off.
    var onPinchZoom: ((Bool) -> Void)? = nil
    /// A pinch to resize text (`TerminalSettings.pinchResizesText`), on any window at any width; set, a pinch is
    /// this and never `onPinchZoom`.
    var onTextPinch: ((GhosttyTextPinch) -> Void)? = nil
    /// A finished drag of an overview resize handle: the pane, the extent, its new size in cells. Nil hides the handles.
    var onResizePane: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)? = nil
    /// A tap on a picture in a pane: the pane and the picture. Nil leaves the tap to the terminal.
    var onImageTap: ((UUID, GhosttyTerminalImage) -> Void)? = nil
    /// Whether the terminal's keyboard is up: a tap then shows its edit menu (`GhosttyTerminalTapMenu`).
    var isTerminalKeyboardUp: (() -> Bool)?
    /// The edit menu's Paste: the clipboard into the terminal, as its keyboard's paste.
    var pasteIntoTerminal: (() -> Void)?
    let sendKeyEventToSurface: (GhosttySurfaceKeyEvent, UUID) -> Bool
    let isMouseCaptured: (UUID) -> Bool
    let submitMouseButton: ((UUID, GhosttySurfaceMouseButtonEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    let submitMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?
    let selectionSource: GhosttyTerminalSelectionSource?
    let coverHeight: CGFloat
    let positionBarBottom: CGFloat
    let widthFactor: CGFloat
    let horizontalPan: GhosttyTerminalHorizontalPan?
    /// Takes back pane views another viewport removes while handing them over, as the kept terminal's panes
    /// leave the screen's own viewport in the same update that shows them here.
    var reclaimsSurfaces = false
    /// Hears of the view made, as the kept terminal does to take a still of it (`GhosttyKeptTerminal.still()`).
    var onViewMade: ((UIView) -> Void)?

    func makeUIView(context: Context) -> GhosttyCompositeViewportContainerView {
        let view = GhosttyCompositeViewportContainerView()
        onViewMade?(view)
        view.reclaimsSurfaces = reclaimsSurfaces
        view.backgroundColor = terminalTheme.terminalBackgroundUIColor
        view.updateSeparatorColor(terminalTheme.terminalCompositeSeparatorUIColor)
        view.updateLinkColor(terminalTheme.terminalLinkUIColor)
        return view
    }

    func updateUIView(_ view: GhosttyCompositeViewportContainerView, context: Context) {
        view.backgroundColor = terminalTheme.terminalBackgroundUIColor
        view.updateSeparatorColor(terminalTheme.terminalCompositeSeparatorUIColor)
        view.updateLinkColor(terminalTheme.terminalLinkUIColor)
        view.onImageTap = onImageTap
        view.isTerminalKeyboardUp = isTerminalKeyboardUp
        view.tapMenu.onPaste = pasteIntoTerminal
        view.onTextPinch = onTextPinch
        view.widthFactor = widthFactor
        if let horizontalPan { view.horizontalPan = horizontalPan }
        view.update(
            projection: projection,
            surfaceLookup: surfaceLookup,
            trackpadDriver: trackpadDriver,
            gestures: GhosttyViewportGestures(
                onSurfaceTap: onSurfaceTap,
                onPreviewSelection: onPreviewSelection,
                onWindowSwipe: onWindowSwipe,
                onPinchZoom: onPinchZoom,
                onResizePane: onResizePane
            ),
            paneInput: GhosttyViewportPaneInput(
                sendKeyEventToSurface: sendKeyEventToSurface,
                isMouseCaptured: isMouseCaptured,
                submitMouseButton: submitMouseButton,
                submitMousePosition: submitMousePosition,
                submitMouseScroll: submitMouseScroll,
                selectionSource: selectionSource
            )
        )
        view.coverHeight = coverHeight
        view.positionBarBottom = positionBarBottom
    }

    static func dismantleUIView(
        _ view: GhosttyCompositeViewportContainerView,
        coordinator: ()
    ) {
        view.dismantle()
    }
}

final class GhosttyCompositeViewportContainerView: UIView,
    UIGestureRecognizerDelegate,
    @preconcurrency UIEditMenuInteractionDelegate
{
    private var surfaceLookup = GhosttyManagedSurfaceLookup.empty
    private var projection = GhosttyTerminalViewportPresentationProjection.empty
    /// See `GhosttyCompositeViewportRepresentable.reclaimsSurfaces`.
    var reclaimsSurfaces = false
    /// This screen's cover over its terminal (`GhosttyCompositeViewportView.coverHeight`). The panes slide as soon
    /// as it changes, in the same update as the screen takes the keyboard's end frame, rather than at the next
    /// layout pass; their frames don't change with it.
    /// Where the position bar runs below the bounds' bottom edge (`GhosttyCompositeViewportView.positionBarBottom`).
    var positionBarBottom: CGFloat = 0 {
        didSet {
            guard positionBarBottom != oldValue else { return }
            placePanIndicator()
        }
    }
    var coverHeight: CGFloat = 0 {
        didSet {
            guard coverHeight != oldValue else { return }
            coverChangedAt = CACurrentMediaTime()
            placePanIndicator()
            UIView.performWithoutAnimation {
                for container in containersBySurfaceID.values {
                    updateCover(of: container, frame: container.frame)
                }
            }
        }
    }
    private var coverChangedAt: TimeInterval = 0
    /// The terminal width setting's factor (`GhosttyCompositeViewportLayout`'s `widthFactor`).
    var widthFactor: CGFloat = 1 {
        didSet {
            guard widthFactor != oldValue else { return }
            setNeedsLayout()
        }
    }
    /// Where a window wider than the screen sits sideways. Each layout sets how far it can pan, and a change of
    /// its offset lays the panes out again: their frames move, their sizes and tmux's don't.
    var horizontalPan = GhosttyTerminalHorizontalPan() {
        didSet {
            guard horizontalPan !== oldValue else { return }
            isObservingPan = false
            setNeedsLayout()
        }
    }
    /// Whether a change of the pan's offset is already watched for (`observedPanOffset`).
    private var isObservingPan = false
    /// The focused pane the pan was last at; showing another sends the pan back to the window's left edge.
    private var panSurfaceID: UUID?
    /// The pan's offset the panes were last laid out at, which their frames include.
    private var laidOutPanOffset: CGFloat = 0
    /// The bar that shows where the window is panned to while it moves (`updatePanIndicator`).
    private let panIndicator = GhosttyHorizontalPanIndicatorView()
    /// The pan's offset the bar last showed.
    private var indicatedPanOffset: CGFloat = 0
    /// The surface whose input the pan follows the cursor after (`onInputSent`): the focused pane's.
    private weak var inputSurface: GhosttyManagedSurface?
    /// The scale the panes were last fitted at (`noteFitScale`).
    private var lastFitScale: CGFloat = 1
    /// While a pinch resizes the text, the scale the panes were fitted at when it began and the grid they showed:
    /// the panes keep that scale, so each size the pinch reaches draws larger or smaller on screen, until tmux's
    /// grid changes for the size the pinch saved (or a short wait after the pinch, when it doesn't change).
    private var textPinchFit: (scale: CGFloat, grid: GhosttyTerminalGridSize)?
    private var textPinchFitRelease: DispatchWorkItem?
    private var containersBySurfaceID: [UUID: GhosttyPaneScrollContainerView] = [:]
    /// The panes' lines in tmux's border cells, behind the panes.
    private let linesView = GhosttyPaneLinesUIView()
    /// The focused pane's box (`GhosttyPaneOutline`), over the panes: its sides on the window's border lie
    /// inside the outer panes, whose backgrounds would hide them from behind.
    private let outlineView = GhosttyPaneOutlineUIView()
    private var separatorColor = UIColor.clear
    private var trackpadDriver: GhosttyKeyboardCursorTrackpadDriver?

    private var onSurfaceTap: ((UUID, Bool) -> Void)?
    /// A tap on an inline image reports the image instead of focusing or clicking.
    var onImageTap: ((UUID, GhosttyTerminalImage) -> Void)?
    var isTerminalKeyboardUp: (() -> Bool)?
    private var onPreviewSelection: ((UUID, TerminalPreviewCandidate) -> Void)?
    private var onWindowSwipe: ((GhosttyRuntimeSelectionDirection) -> Void)?
    private var onPinchZoom: ((Bool) -> Void)?
    /// A pinch to resize text; set, a pinch on any window is this and never `onPinchZoom`.
    var onTextPinch: ((GhosttyTextPinch) -> Void)?
    private var onResizePane: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)?
    /// The overview's resize handles, over the panes.
    private let resizeHandlesView = GhosttyPaneResizeHandlesUIView()
    private var pinchZoomGesture = GhosttyPinchZoomGesture()
    private var sendKeyEventToSurface: ((GhosttySurfaceKeyEvent, UUID) -> Bool)?
    private var isMouseCaptured: (UUID) -> Bool = { _ in false }
    private var submitMouseButton: ((UUID, GhosttySurfaceMouseButtonEvent) -> GhosttyMouseInputSubmissionOutcome)?
    private var submitMousePosition: ((UUID, CGPoint, GhosttySurfaceKeyEvent.Mods) -> GhosttyMouseInputSubmissionOutcome)?
    private var submitMouseScroll: ((UUID, GhosttySurfaceMouseScrollEvent) -> GhosttyMouseInputSubmissionOutcome)?
    private var selectionSource: GhosttyTerminalSelectionSource?

    private var activePanAxis: GhosttySurfacePanGesture.Axis?
    private var didNavigateForActivePan = false
    private weak var localSelectionSurface: GhosttyManagedSurface?
    private weak var localSelectionControlSurface: GhosttyKitControlSurface?
    private var longPressOriginalPoint: CGPoint?
    /// The pane a terminal drag sends arrows to, through its re-grip window.
    private weak var arrowSurface: GhosttyManagedSurface?
    private var selectionSnapshot = GhosttyLocalSelectionSnapshot.inactive
    private var previewSelectionContext = TerminalPreviewSelectionContext()
    private var selectionMenuPreparation: Task<Void, Never>?
    private var selectionGeneration: UInt64 = 0
    private var preparedSelection: (context: SelectionMenuContext, text: String)?

    /// The visible text protects local selections and the explicit hyperlink context from being reused
    /// after output or an edit.
    private struct SelectionMenuContext {
        let generation: UInt64
        let surface: GhosttyManagedSurface
        let control: GhosttyKitControlSurface
        let visibleText: String
        let preview: TerminalPreviewSelectionContext

        var explicitTarget: String? { preview.explicitTarget(for: visibleText) }
    }

    private lazy var startSelectionHandle = makeSelectionHandle(
        endpoint: GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_START
    )
    private lazy var endSelectionHandle = makeSelectionHandle(
        endpoint: GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_END
    )

    private lazy var panRecognizer: UIPanGestureRecognizer = {
        let recognizer = UIPanGestureRecognizer(
            target: self,
            action: #selector(handleSurfacePan(_:))
        )
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        return recognizer
    }()

    /// Two fingers, so it never takes the one-finger window swipe.
    private lazy var pinchRecognizer: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(
            target: self,
            action: #selector(handlePinch(_:))
        )
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        recognizer.isEnabled = false
        return recognizer
    }()

    private lazy var surfaceTapRecognizer: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(
            target: self,
            action: #selector(handleSurfaceTap(_:))
        )
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var selectionLongPressRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleSelectionLongPress(_:))
        )
        recognizer.minimumPressDuration = 0.45
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        return recognizer
    }()

    /// Inside the re-grip window after a drag that sent arrows, a touch carries on at once, without the hold, so it
    /// begins on touch-down and keeps scrolling and the tap out of it.
    private lazy var arrowRegripRecognizer: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleArrowRegrip(_:))
        )
        recognizer.minimumPressDuration = 0
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var selectionEditMenuInteraction = UIEditMenuInteraction(delegate: self)
    lazy var tapMenu = makeTapMenu()

    /// Lights up a path or address under a finger resting on it, with a tick, so a tap visibly opens it
    /// (`GhosttySurfacePressFeedback`).
    private lazy var pressObserver: GhosttySurfacePressObserver = {
        let recognizer = GhosttySurfacePressObserver()
        recognizer.delegate = self
        recognizer.onBegan = { [weak self] in self?.pressBegan(at: $0) }
        recognizer.onMoved = { [weak self] in self?.pressMoved(to: $0) }
        recognizer.onLifted = { [weak self] in self?.pressLifted() }
        recognizer.onEnded = { [weak self] in self?.pressEnded() }
        return recognizer
    }()
    private var pressFeedbackGate = GhosttySurfacePressFeedback()
    /// The press's container, asked whether it scrolls, and its highlight's outline, drawn once the press settles.
    private var pendingPress: (container: GhosttyPaneScrollContainerView, path: UIBezierPath)?
    private var pressSettle: DispatchWorkItem?
    /// Set while a tap's flash, lit as it lifted, is still showing.
    private var pressFlashUntil: TimeInterval = 0
    /// What the press lit up, for the tap that ends it to open: the same target, even if the screen redrew
    /// between touch-down and lift. Taken by that tap; dropped when the finger moves off or the next press starts.
    private var pressTarget: (surfaceID: UUID, target: TerminalTapTarget)?
    /// The path or address a long press selected whole, whose menu is its own until the selection changes.
    private var targetSelection: TerminalTapTarget?
    private let pressHighlightLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.zPosition = 1_000
        layer.opacity = 0
        return layer
    }()
    private let pressFeedback = UIImpactFeedbackGenerator(style: .light)
    private var linkColor = UIColor.systemCyan

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Bottom panes run past the bounds, under the toolbar (`TerminalBottomOverscan`), and top panes above
        // them, under the top bars (`TerminalTopOverscan`).
        clipsToBounds = false
        addSubview(linesView)
        addSubview(outlineView)
        addSubview(panIndicator)
        NotificationCenter.default.addObserver(
            self, selector: #selector(bottomOverscanDidChange),
            name: TerminalBottomOverscan.didChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(bottomOverscanDidChange),
            name: TerminalTopOverscan.didChange, object: nil
        )
        panRecognizer.delegate = self
        surfaceTapRecognizer.require(toFail: selectionLongPressRecognizer)
        surfaceTapRecognizer.require(toFail: arrowRegripRecognizer)
        addGestureRecognizer(panRecognizer)
        addGestureRecognizer(pinchRecognizer)
        addGestureRecognizer(selectionLongPressRecognizer)
        addGestureRecognizer(arrowRegripRecognizer)
        addGestureRecognizer(surfaceTapRecognizer)
        addGestureRecognizer(pressObserver)
        layer.addSublayer(pressHighlightLayer)
        addInteraction(selectionEditMenuInteraction)
        addInteraction(tapMenu.interaction)
        addSubview(resizeHandlesView)
        resizeHandlesView.onResize = { [weak self] paneID, axis, cells in
            self?.onResizePane?(paneID, axis, cells)
        }
        addSubview(startSelectionHandle)
        addSubview(endSelectionHandle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The kept terminal shown while reconnecting never takes the toolbar's touches.
        if window != nil, !reclaimsSurfaces {
            TerminalBottomOverscan.touchTarget = self
        } else if TerminalBottomOverscan.touchTarget === self {
            TerminalBottomOverscan.touchTarget = nil
        }
    }

    /// The bottom panes draw on under the toolbar and the top panes under the top bars, and take the touches
    /// forwarded from there.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        var area = bounds
        area.origin.y -= TerminalTopOverscan.points
        area.size.height += TerminalTopOverscan.points + TerminalBottomOverscan.points
        return area.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let inset = (GhosttySelectionHandleView.hitTargetSize - startSelectionHandle.bounds.width) / 2
        guard !startSelectionHandle.isHidden,
              !endSelectionHandle.isHidden,
              startSelectionHandle.frame.insetBy(dx: -inset, dy: -inset).contains(point),
              endSelectionHandle.frame.insetBy(dx: -inset, dy: -inset).contains(point)
        else { return super.hitTest(point, with: event) }

        let startDistance = point.squaredDistance(to: startSelectionHandle.center)
        let endDistance = point.squaredDistance(to: endSelectionHandle.center)
        let handle = startDistance <= endDistance
            ? startSelectionHandle
            : endSelectionHandle
        return handle.hitTest(convert(point, to: handle), with: event)
    }

    func updateLinkColor(_ linkColor: UIColor) {
        self.linkColor = linkColor
    }

    func updateSeparatorColor(_ separatorColor: UIColor) {
        guard !self.separatorColor.isEqual(separatorColor) else { return }
        self.separatorColor = separatorColor
        flushLayoutIfPossible()
    }

    func update(
        projection: GhosttyTerminalViewportPresentationProjection,
        surfaceLookup: GhosttyManagedSurfaceLookup,
        trackpadDriver: GhosttyKeyboardCursorTrackpadDriver,
        gestures: GhosttyViewportGestures,
        paneInput: GhosttyViewportPaneInput
    ) {
        let pinchActive = pinchRecognizer.state == .began || pinchRecognizer.state == .changed
        if projection.isServerZoomed != self.projection.isServerZoomed, !pinchActive {
            pinchZoomGesture.observeZoomChange()
        }
        // The first pane a viewport shows keeps the pan, so the kept terminal appearing over a reconnect shows the
        // window where the screen had it.
        if let focused = projection.focusedSurfaceID, focused != panSurfaceID {
            if panSurfaceID != nil {
                // The user didn't pan, so the bar stays out of this move.
                horizontalPan.reset()
                indicatedPanOffset = 0
                panIndicator.dismiss()
            }
            panSurfaceID = focused
        }
        self.projection = projection
        self.surfaceLookup = surfaceLookup
        self.trackpadDriver = trackpadDriver
        self.onSurfaceTap = gestures.onSurfaceTap
        self.onPreviewSelection = gestures.onPreviewSelection
        self.onWindowSwipe = gestures.onWindowSwipe
        self.onPinchZoom = gestures.onPinchZoom
        self.onResizePane = gestures.onResizePane
        let pinchEnabled = GhosttyTextPinch.isPinchEnabled(
            resizesText: onTextPinch != nil, zoomsPanes: gestures.onPinchZoom != nil, paneCount: projection.panes.count
        )
        if pinchRecognizer.isEnabled != pinchEnabled {
            pinchRecognizer.isEnabled = pinchEnabled
            pinchZoomGesture = GhosttyPinchZoomGesture()
        }
        self.sendKeyEventToSurface = paneInput.sendKeyEventToSurface
        self.isMouseCaptured = paneInput.isMouseCaptured
        self.submitMouseButton = paneInput.submitMouseButton
        self.submitMousePosition = paneInput.submitMousePosition
        self.submitMouseScroll = paneInput.submitMouseScroll
        self.selectionSource = paneInput.selectionSource

        // A wide window pans on one window as on many; only a window swipe needs another window to go to.
        if activePanAxis == .horizontal, !projection.canNavigateWindows,
           !GhosttySurfacePanGesture.horizontalDragPans(widthFactor: widthFactor) {
            resetActivePanState()
        }
        syncVisibleSurfaces()
        bindInputSurface()
        if reclaimsSurfaces {
            // The viewport giving the panes up may retire them after this update, in the same pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil || self.superview != nil else { return }
                self.syncVisibleSurfaces()
                self.setNeedsLayout()
            }
        }
        if let arrowSurface, !isShown(arrowSurface) {
            cancelArrowGesture()
        }
        if localSelectionSurface != nil {
            if exactLocalSelectionSurface() == nil {
                cancelLocalSelectionInteraction()
            } else {
                layoutSelectionHandles()
            }
        }
        if localSelectionSurface == nil {
            restoreLocalSelectionIfPresent()
        }
        flushLayoutIfPossible()
    }

    func dismantle() {
        disableInteractions()
        resetActivePanState()
        unbindInputSurface()
        for container in containersBySurfaceID.values {
            retire(container: container)
        }
        containersBySurfaceID.removeAll()
        surfaceLookup = .empty
        projection = .empty
    }

    private func disableInteractions() {
        cancelArrowGesture()
        cancelLocalSelectionInteraction()
        onSurfaceTap = nil
        onPreviewSelection = nil
        onWindowSwipe = nil
        onResizePane = nil
        sendKeyEventToSurface = nil
        isMouseCaptured = { _ in false }
        submitMouseButton = nil
        submitMousePosition = nil
        submitMouseScroll = nil
        selectionSource = nil
        trackpadDriver = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutVisibleSurfaces()
        layoutSelectionHandles()
        updatePanIndicator()
    }

    /// Shows the position bar on a change of the pan's offset; at the screen's width there is nothing to show.
    private func updatePanIndicator() {
        placePanIndicator()
        guard widthFactor > 1, horizontalPan.maxOffset > 0 else {
            indicatedPanOffset = horizontalPan.offset
            panIndicator.dismiss()
            return
        }
        guard horizontalPan.offset != indicatedPanOffset else { return }
        indicatedPanOffset = horizontalPan.offset
        panIndicator.show(shown: horizontalPan.shownFraction(viewWidth: bounds.width))
    }

    /// The bar runs at the screen's foot, below the bounds (`positionBarBottom`), inset like the toolbars.
    private func placePanIndicator() {
        let inset: CGFloat = 16
        let height = GhosttyHorizontalPanIndicatorView.height
        panIndicator.frame = CGRect(
            x: bounds.minX + inset,
            y: bounds.maxY + positionBarBottom - height,
            width: max(0, bounds.width - 2 * inset),
            height: height
        )
    }

    private func syncVisibleSurfaces() {
        let startedAt = GhosttyRuntimeTrace.perfEnabled
            ? GhosttyRuntimeTrace.nowNanos()
            : nil
        defer {
            if let startedAt {
                GhosttyRuntimeTrace.perf(
                    "viewport.sync panes=\(projection.panes.count) attached=\(containersBySurfaceID.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt))"
                )
            }
        }

        let desiredIDs = Set(projection.panes.compactMap { pane in
            pane.visibleFrame == nil ? nil : pane.id
        })
        let retiredSurfaceIDs = containersBySurfaceID.keys.filter {
            !desiredIDs.contains($0)
        }
        // One pane taking another's place (a switch in a zoomed window) holds the old pane's frame over the new
        // one until its output is quiet: tmux resizes it to the window right after, and it redraws for that. A pane
        // already at the size it shows at (a window of one pane) isn't resized, and shows at once. A full-screen
        // program's pane holds its own screen as it hid, when that was at the size it shows at, instead: the
        // program's, not the other pane's, while it reprints.
        let arrivingSurfaces = desiredIDs.filter { containersBySurfaceID[$0] == nil }
            .compactMap { surfaceLookup.managedSurface(for: $0) }
        if retiredSurfaceIDs.count == 1, arrivingSurfaces.count == 1, let arriving = arrivingSurfaces.first,
           let leavingContainer = containersBySurfaceID[retiredSurfaceIDs[0]],
           let leaving = leavingContainer.attachedSurface,
           let frame = projection.panes.first(where: { $0.id == arriving.id })?.visibleFrame,
           arriving.switchHolds(toShowAt: frame) {
            let widens = arriving.switchWidens(toShowAt: frame)
            if let kept = arriving.keptFrame(toShowAt: frame) {
                arriving.beginRedrawSettle(.paneSwitch, heldFrame: .kept, widens: widens) { kept }
            } else {
                // The pane left's frame is its whole surface: it sits where that pane showed it, its travel and
                // all, not at the arriving pane's travel, which stays as it was under the hold.
                arriving.beginRedrawSettle(
                    .paneSwitch, heldFrame: .leaving, heldFrameRise: leavingContainer.surfaceRise, widens: widens
                ) { leaving.currentFrame() }
            }
        }
        for surfaceID in retiredSurfaceIDs {
            guard let container = containersBySurfaceID.removeValue(forKey: surfaceID)
            else { continue }
            retire(container: container)
        }

        for pane in projection.panes where pane.visibleFrame != nil {
            guard let surface = surfaceLookup.managedSurface(for: pane.id) else {
                if let container = containersBySurfaceID.removeValue(forKey: pane.id) {
                    retire(container: container)
                }
                continue
            }
            let container = containersBySurfaceID[pane.id] ?? GhosttyPaneScrollContainerView(claiming: reclaimsSurfaces)
            containersBySurfaceID[pane.id] = container
            if container.onRendererFrame == nil {
                container.onRendererFrame = { [weak self, weak container] in
                    guard let self, let container else { return }
                    self.paneShowedFrame(container)
                }
            }
            container.backgroundColor = .clear
            _ = container.update(
                surface: surface,
                displayScale: paneDisplayScale,
                submitRouteForwardedMouseScroll: submitMouseScroll,
                submitRouteForwardedMousePosition: submitMousePosition
            )
            if container.superview !== self {
                container.removeFromSuperview()
                addSubview(container)
            }
        }
        insertSubview(panIndicator, belowSubview: startSelectionHandle)
        bringSubviewToFront(startSelectionHandle)
        bringSubviewToFront(endSelectionHandle)
    }

    private func retire(container: GhosttyPaneScrollContainerView) {
        container.onRendererFrame = nil
        container.detachCurrentSurfaceForRemoval()
        container.removeFromSuperview()
    }

    @objc private func bottomOverscanDidChange() {
        setNeedsLayout()
    }

    /// Puts a pane `size` big where it shows, `shown`, drawn at `scale`: its frame, or its bounds, centre and
    /// transform when it is scaled to fit. True when anything moved.
    private func place(
        _ container: GhosttyPaneScrollContainerView, size: CGSize, shown: CGRect, scale: CGFloat
    ) -> Bool {
        let transform = scale == 1 ? CGAffineTransform.identity : CGAffineTransform(scaleX: scale, y: scale)
        guard container.transform != transform || container.bounds.size != size || container.frame != shown else {
            return false
        }
        container.transform = .identity
        if scale == 1 {
            container.frame = shown
        } else {
            container.bounds = CGRect(origin: .zero, size: size)
            container.center = CGPoint(x: shown.midX, y: shown.midY)
            container.transform = transform
        }
        return true
    }

    /// Logs the scale the panes are fitted at when it changes (`pane.scaled`): below 1 while a wider client
    /// owns the window's size.
    private func noteFitScale(_ scale: CGFloat, grid: GhosttyTerminalGridSize) {
        guard scale != lastFitScale else { return }
        lastFitScale = scale
        VoiceMuxLog.info(.terminal, "pane.scaled", [
            "scale": String(format: "%.3f", scale), "columns": grid.columns, "width": Int(bounds.width),
        ])
    }

    /// Each pane slides by what covers its own rows; the container clips, so a slid pane hides only its own top rows.
    /// `frame` is where the pane shows; a pane fitted at a scale takes the cover in its own, unscaled points.
    private func updateCover(of container: GhosttyPaneScrollContainerView, frame: CGRect) {
        let cover = GhosttyPaneScrollGeometry.paneCover(
            paneFrame: frame, terminalTop: bounds.minY, terminalBottom: bounds.maxY, cover: coverHeight
        )
        let scale = container.transform.a > 0 ? container.transform.a : 1
        let hiddenTop = GhosttyPaneScrollGeometry.slideHiddenTop(
            hiddenTop: cover.hiddenTop, visibleHeight: cover.visibleHeight, cover: cover.cover,
            cellHeight: (projection.cellMetrics?.pointHeight ?? 0) * scale,
            isLandscape: window.map { $0.bounds.width > $0.bounds.height } ?? false
        )
        container.updateCover(
            height: cover.cover / scale, visibleHeight: cover.visibleHeight / scale, hiddenTop: hiddenTop / scale,
            changedAt: coverChangedAt
        )
    }

    private func layoutVisibleSurfaces() {
        let startedAt = GhosttyRuntimeTrace.perfEnabled
            ? GhosttyRuntimeTrace.nowNanos()
            : nil
        let inks = GhosttyPaneLinesUIView.Inks(separator: separatorColor, focus: VoiceMuxAccent.uiPaneFocus)
        let panOffset = observedPanOffset()
        // tmux's grid changed under a pinch's held fit: the new size arrived, and the width fits it again.
        if let held = textPinchFit, held.grid != projection.windowGrid {
            textPinchFit = nil
            textPinchFitRelease?.cancel()
            textPinchFitRelease = nil
        }
        func makeLayout(panOffset: CGFloat) -> GhosttyCompositeViewportLayout? {
            guard let grid = projection.windowGrid, let cell = projection.cellMetrics else { return nil }
            return GhosttyCompositeViewportLayout(
                bounds: bounds,
                grid: grid,
                cellMetrics: cell,
                gridShift: TerminalTopOverscan.gridShift(
                    cellHeight: CGFloat(cell.pixelHeight) / CGFloat(cell.contentScale),
                    scale: CGFloat(cell.contentScale)
                ),
                widthFactor: widthFactor,
                panOffset: panOffset,
                heldFitScale: textPinchFit?.scale
            )
        }
        guard let grid = projection.windowGrid,
              let cell = projection.cellMetrics,
              var layout = makeLayout(panOffset: panOffset)
        else {
            linesView.update(lines: [], layout: nil, inks: inks)
            outlineView.update(stroke: nil, color: inks.focus)
            resizeHandlesView.update(projection: .empty, origin: .zero, cellSize: .zero, enabled: false)
            return
        }
        // At the screen's width nothing pans, even the half point a grid may run past the bounds unfitted.
        let panRange = widthFactor > 1 ? layout.maxPanOffset : 0
        laidOutPanOffset = panOffset
        if horizontalPan.maxOffset != panRange {
            horizontalPan.setRange(maxOffset: panRange)
            // A smaller range (a turn, a lower width) pulls the offset in; lay out at it now, not a pass later.
            if horizontalPan.offset != panOffset, let clamped = makeLayout(panOffset: horizontalPan.offset) {
                layout = clamped
                laidOutPanOffset = horizontalPan.offset
            }
        }
        var changed = false
        // Pane frames are exact cell geometry. A layout pass can run inside another animation,
        // such as the system keyboard's; animating a pane there leaves a position animation
        // running that adds its offset to the next authoritative layout. Each moved pane also
        // lays itself out here, so its own frames stay out of that animation too.
        UIView.performWithoutAnimation {
            // Behind the panes, their lines take the grid's canvas the same way (`GhosttyPaneLinesUIView`).
            // A grid wider than the screen (a wider client owns the window) shows fitted to its width: the panes
            // keep their size and draw scaled, and what draws over them is placed at that scale.
            let fitted = layout.fitted
            noteFitScale(layout.fitScale, grid: grid)
            linesView.frame = CGRect(origin: fitted.origin, size: fitted.canvasSize)
            linesView.update(lines: projection.paneLines, layout: fitted, inks: inks)
            placeOutline(layout: fitted, color: inks.focus)
            let allowsDiagonalScroll = GhosttySurfacePanGesture.horizontalDragPans(widthFactor: widthFactor)
            for pane in projection.panes {
                guard let visibleFrame = pane.visibleFrame,
                      let container = containersBySurfaceID[pane.id]
                else { continue }
                container.allowsDiagonalScroll = allowsDiagonalScroll
                // The agent's highlight outlines panes with this same `frame(for:)`
                // (`AgentHighlightViewportAnchors`); keep the two on one layout.
                let rowsBelow = visibleFrame.y + visibleFrame.rows >= grid.rows
                    ? UInt32(TerminalBottomOverscan.rows(cellHeight: layout.cellSize.height)) : 0
                // A top pane's surface starts its rows above the bounds, so tmux's first row lands at the top.
                let rowsAbove = visibleFrame.y == 0
                    ? UInt32(TerminalTopOverscan.rows(
                        cellHeight: layout.cellSize.height, scale: CGFloat(cell.contentScale)
                    ))
                    : 0
                let targetFrame = layout.surfaceFrame(for: visibleFrame, rowsBelow: rowsBelow, rowsAbove: rowsAbove)
                let shown = layout.fittedFrame(targetFrame)
                guard place(container, size: targetFrame.size, shown: shown, scale: layout.fitScale) else {
                    updateCover(of: container, frame: shown)
                    continue
                }
                container.layoutIfNeeded()
                updateCover(of: container, frame: shown)
                changed = true
            }
            placeResizeHandles(layout: fitted)
            placeSurfaceBottomProbe(cellHeight: fitted.cellSize.height)
        }
        if let startedAt {
            GhosttyRuntimeTrace.perf(
                "viewport.layout bounds=\(ghosttyDiagnosticRect(bounds)) panes=\(containersBySurfaceID.count) changed=\(changed) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt))"
            )
        }
    }

    // MARK: Following the cursor

    /// Follows the cursor after the user's input to the focused pane, and only that pane's.
    private func bindInputSurface() {
        // The kept terminal shown over a reconnect takes no input.
        let focused = reclaimsSurfaces
            ? nil : projection.focusedSurfaceID.flatMap { containersBySurfaceID[$0]?.attachedSurface }
        guard focused !== inputSurface else { return }
        unbindInputSurface()
        inputSurface = focused
        focused?.onInputSent = { [weak self] in
            guard let self else { return }
            self.horizontalPan.noteInput(at: CACurrentMediaTime())
            self.followCursor()
        }
    }

    private func unbindInputSurface() {
        inputSurface?.onInputSent = nil
        inputSurface = nil
    }

    /// The focused pane's new frame may have moved its cursor; for a second after the user's input
    /// (`GhosttyTerminalHorizontalPan.followSpan`) the pan follows it. Output with no input in that time never pans.
    private func paneShowedFrame(_ container: GhosttyPaneScrollContainerView) {
        // A frame alone must not move the view while new rows wait below a drag (the surface's `newRowsBelow` hold
        // has a count); the user's own input still follows as normal.
        guard horizontalPan.maxOffset > 0,
              let surface = container.attachedSurface, surface === inputSurface,
              horizontalPan.followsCursor(at: CACurrentMediaTime())
        else { return }
        followCursor()
    }

    /// Pans the least that shows the focused pane's cursor: sideways only, and never at the screen's width.
    private func followCursor() {
        guard horizontalPan.maxOffset > 0,
              let surface = inputSurface, surface.view.isDescendant(of: self),
              let cell = surface.controlSurface.cursorGeometry()
        else { return }
        // The cursor's cell is in the surface view's points; the pane's frame takes it to this view, and the offset
        // the panes are laid out at takes it on to the canvas.
        let shown = surface.view.convert(cell, to: self)
        horizontalPan.show(
            cursorMinX: shown.minX + laidOutPanOffset,
            cursorMaxX: shown.maxX + laidOutPanOffset,
            viewWidth: bounds.width
        )
    }

    /// The pan's offset for this layout. A change of it lays the panes out again; the pan is watched from the
    /// first read until the change, then again from the layout that follows.
    private func observedPanOffset() -> CGFloat {
        let pan = horizontalPan
        guard !isObservingPan else { return pan.offset }
        isObservingPan = true
        return withObservationTracking { pan.offset } onChange: { [weak self, weak pan] in
            // The pan is the main actor's; this runs as its offset is set.
            MainActor.assumeIsolated {
                guard let self, let pan, self.horizontalPan === pan else { return }
                self.isObservingPan = false
                self.setNeedsLayout()
            }
        }
    }

    /// For UI tests: a point at the bottom of the lowest pane's surface, so a test can see where the terminal
    /// ends against the screen's bottom edge. Its value is the row height, so a test can tell where the row
    /// boundaries fall. Debug builds only, as the screen's other probes.
    private func placeSurfaceBottomProbe(cellHeight: CGFloat) {
#if DEBUG
        guard GhosttySurfaceScreenPerfProbe.isEnabled else { return }
        placeRedrawProbes()
        guard let bottom = containersBySurfaceID.values.map(\.frame.maxY).max() else { return }
        surfaceBottomProbe.frame = CGRect(x: 0, y: bottom - 1, width: 1, height: 1)
        surfaceBottomProbe.accessibilityValue = "\(cellHeight)"
        if surfaceBottomProbe.superview !== self { addSubview(surfaceBottomProbe) }
#endif
    }

#if DEBUG
    /// For the redraw tests: the focused pane's top rows and scroll state (`terminal.pane.rows`), its scroll
    /// view's geometry (`terminal.pane.document`), and the log events they count (`terminal.log.events`). The
    /// screen's own viewport has them, not the kept terminal's, so each is on screen once.
    private func placeRedrawProbes() {
        guard !reclaimsSurfaces else { return }
        var probes = [paneRowsProbe, paneDocumentProbe, logEventsProbe, panProbe]
        if GhosttyScrollFrameProbe.isEnabled {
            probes.append(scrollOracleProbe)
            GhosttyScrollFrameProbe.shared.start { [weak self] in self?.focusedContainer }
        }
        for (index, probe) in probes.enumerated() {
            probe.frame = CGRect(x: CGFloat(index), y: 0, width: 1, height: 1)
            if probe.superview !== self { addSubview(probe) }
        }
    }

    /// The scroll soak's oracle report (`GhosttyScrollFrameProbe`).
    private lazy var scrollOracleProbe = GhosttyTestingProbeView(
        identifier: "terminal.scroll.oracle", label: "Scroll oracle"
    ) { GhosttyScrollFrameProbe.shared.report }

    /// The focused pane's container, or the only one.
    private var focusedContainer: GhosttyPaneScrollContainerView? {
        if let id = projection.focusedSurfaceID, let container = containersBySurfaceID[id] { return container }
        return containersBySurfaceID.count == 1 ? containersBySurfaceID.values.first : nil
    }

    private lazy var paneRowsProbe = GhosttyTestingProbeView(identifier: "terminal.pane.rows", label: "Pane rows") {
        [weak self] in self?.focusedContainer?.testingRowsDescription ?? ""
    }

    private lazy var paneDocumentProbe = GhosttyTestingProbeView(
        identifier: "terminal.pane.document", label: "Pane document"
    ) { [weak self] in self?.focusedContainer?.testingDocumentDescription ?? "" }

    /// The pan's offset and how far it can go, in whole points: "<offset>/<maxOffset>".
    private lazy var panProbe = GhosttyTestingProbeView(identifier: "terminal.pan", label: "Pan") { [weak self] in
        guard let pan = self?.horizontalPan else { return "" }
        return "\(Int(pan.offset.rounded()))/\(Int(pan.maxOffset.rounded()))"
    }

    private lazy var logEventsProbe = GhosttyTestingProbeView(identifier: "terminal.log.events", label: "Log events") {
        VoiceMuxLogTestTap.shared.text
    }

    private lazy var surfaceBottomProbe: UIView = {
        let probe = UIView()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = true
        probe.accessibilityLabel = "Terminal bottom"
        probe.accessibilityIdentifier = "terminal.surface.bottom"
        return probe
    }()
#endif

    /// Above the panes.
    private func placeResizeHandles(layout: GhosttyCompositeViewportLayout) {
        resizeHandlesView.frame = bounds
        resizeHandlesView.update(
            projection: projection,
            origin: layout.origin,
            cellSize: layout.cellSize,
            enabled: onResizePane != nil
        )
        insertSubview(resizeHandlesView, belowSubview: startSelectionHandle)
        insertSubview(outlineView, belowSubview: resizeHandlesView)
    }

    /// Over the whole screen, so the outline's top and bottom sides can reach its edges past the bounds.
    private func placeOutline(layout: GhosttyCompositeViewportLayout, color: UIColor) {
        // Across, the window's own width; down, from the screen's top edge to its bottom edge, which the
        // overscans measure from the bounds.
        let windowFrame = window.map { convert($0.bounds, from: $0) } ?? bounds
        let screen = CGRect(
            x: windowFrame.minX,
            y: bounds.minY - TerminalTopOverscan.points,
            width: windowFrame.width,
            height: bounds.height + TerminalTopOverscan.points + TerminalBottomOverscan.points
        )
        outlineView.frame = screen
        let stroke = projection.paneOutline?.stroke(
            origin: CGPoint(x: layout.origin.x - screen.minX, y: layout.origin.y - screen.minY),
            cellSize: layout.cellSize,
            screen: CGRect(origin: .zero, size: screen.size),
            displayCornerRadius: displayCornerRadius
        )
        outlineView.update(stroke: stroke, color: color)
    }

    private var displayCornerRadius: CGFloat {
        guard let window else { return 0 }
        let screen = window.screen
        return DisplayCornerRadius.points(
            portraitSize: screen.bounds.size,
            scale: screen.scale,
            isPad: traitCollection.userInterfaceIdiom == .pad,
            hasHomeIndicator: window.safeAreaInsets.bottom > 0
        )
    }

    private func flushLayoutIfPossible() {
        guard bounds.width > 1, bounds.height > 1 else {
            setNeedsLayout()
            return
        }
        layoutVisibleSurfaces()
    }

    @objc
    private func handleSelectionLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            beginTerminalLongPress(recognizer)
        case .changed:
            updateTerminalLongPress(recognizer)
        case .ended:
            endTerminalLongPress()
        case .cancelled, .failed:
            cancelArrowGesture()
            reconcileLocalSelectionAfterLongPress()
        case .possible:
            break
        @unknown default:
            cancelArrowGesture()
            cancelLocalSelectionInteraction()
        }
    }

    private func beginTerminalLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard let driver = trackpadDriver,
              let (surfaceID, surface, _) = visibleSurface(
                  at: recognizer.location(in: self)
              )
        else { return }
        // A hold makes its pane the one in use, as a tap does, so the arrows a drag sends and the typing after
        // it go to the pane under the thumb.
        if surfaceID != projection.focusedSurfaceID {
            onSurfaceTap?(surfaceID, false)
        }

        cancelLocalSelectionInteraction()
        localSelectionSurface = surface
        localSelectionControlSurface = surface.controlSurface
        longPressOriginalPoint = recognizer.location(in: surface.view)
        surface.onLocalSelectionGeometryChange = { [weak self] in
            self?.refreshLocalSelectionGeometry()
        }
        arrowSurface = surface
        driver.begin(
            owner: self,
            at: recognizer.location(in: nil),
            source: .terminal,
            sendKeyEvent: { [weak self, weak surface] event in
                guard let self, let surface, self.isShown(surface) else { return false }
                return self.sendKeyEventToSurface?(event, surface.id) == true
            }
        )
    }

    private func updateTerminalLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard let driver = trackpadDriver, exactLocalSelectionSurface() != nil else {
            cancelArrowGesture()
            cancelLocalSelectionInteraction()
            return
        }
        driver.update(owner: self, at: recognizer.location(in: nil))
    }

    private func endTerminalLongPress() {
        guard let driver = trackpadDriver else {
            cancelLocalSelectionInteraction()
            return
        }
        guard driver.end(owner: self) != .steered else {
            reconcileLocalSelectionAfterLongPress()
            return
        }

        guard let point = longPressOriginalPoint,
              let (surface, control) = exactLocalSelectionSurface()
        else {
            cancelLocalSelectionInteraction()
            return
        }

        // A hold on a path or address selects all of it, over every row it wraps onto, with a menu of its own.
        if onPreviewSelection != nil, let target = surface.tapTarget(at: point), target.span != nil,
           case .snapshot(let snapshot) = surface.selectWhole(target), snapshot.isActive {
            longPressOriginalPoint = nil
            previewSelectionContext.selectionDidChange()
            applySelectionOutcome(.snapshot(snapshot), presentMenu: false)
            presentTargetMenu(for: target)
            return
        }

        switch surface.selectLink(at: point) {
        case .match(let snapshot, let explicitTarget):
            longPressOriginalPoint = nil
            previewSelectionContext.setAutomaticSelection(
                visibleText: control.readSelection(),
                explicitTarget: explicitTarget
            )
            applySelectionOutcome(.snapshot(snapshot), presentMenu: false)
            presentSelectionCopyMenu(completing: (point, explicitTarget == nil ? .link : .explicitLink))
        case .noMatch:
            longPressOriginalPoint = nil
            previewSelectionContext.selectionDidChange()
            applySelectionOutcome(surface.selectWord(at: point), presentMenu: false)
            presentSelectionCopyMenu(completing: (point, .word))
        case .unavailable:
            reconcileLocalSelectionAfterLongPress()
        }
    }

    private func invalidateSelectionMenu() {
        selectionMenuPreparation?.cancel()
        selectionMenuPreparation = nil
        preparedSelection = nil
        selectionGeneration &+= 1
    }

    private func selectionMenuContext() -> SelectionMenuContext? {
        guard selectionSnapshot.isActive, let (surface, control) = exactLocalSelectionSurface(),
              let text = control.readSelection(), !text.isEmpty
        else { return nil }
        return SelectionMenuContext(
            generation: selectionGeneration, surface: surface, control: control,
            visibleText: text, preview: previewSelectionContext
        )
    }

    private func isCurrent(_ context: SelectionMenuContext) -> Bool {
        guard context.generation == selectionGeneration, selectionSnapshot.isActive,
              let (surface, control) = exactLocalSelectionSurface()
        else { return false }
        return surface === context.surface && control === context.control
            && control.readSelection() == context.visibleText
            && previewSelectionContext == context.preview
    }

    private func menuSelectionText(for context: SelectionMenuContext) async -> String? {
        guard !Task.isCancelled, isCurrent(context) else { return nil }
        guard let source = selectionSource,
              let text = await source.readText(context.surface.id, false), !text.isEmpty,
              !Task.isCancelled, isCurrent(context)
        else { return nil }
        return text
    }

    /// Embedded destinations need no backend inspection. Plain-text targets use completed backend
    /// text and refresh the existing menu once; dismissed or obsolete selections stay dismissed.
    private func prepareSelectionMenu(completing link: (CGPoint, GhosttyLongPressSelection)?) {
        invalidateSelectionMenu()
        if selectionMenuContext()?.explicitTarget != nil { return }
        guard let (surface, control) = exactLocalSelectionSurface(), let source = selectionSource else { return }
        let generation = selectionGeneration
        selectionMenuPreparation = Task { @MainActor [weak self] in
            defer {
                if let self, self.selectionGeneration == generation { self.selectionMenuPreparation = nil }
            }
            let isComplete: Bool
            if let link, !Task.isCancelled {
                isComplete = await source.completeLink(surface.id, link.0, link.1)
            } else {
                isComplete = true
            }
            guard !Task.isCancelled, let self, self.selectionGeneration == generation,
                  let (currentSurface, currentControl) = self.exactLocalSelectionSurface(),
                  currentSurface === surface, currentControl === control
            else { return }
            self.applySelectionOutcome(surface.selectionSnapshot(), presentMenu: false)
            self.selectionEditMenuInteraction.updateVisibleMenuPosition(animated: true)
            guard isComplete else { return }
            guard let context = self.selectionMenuContext() else { return }
            guard let text = await self.menuSelectionText(for: context),
                  !Task.isCancelled, self.isCurrent(context)
            else { return }
            self.preparedSelection = (context, text)
            self.selectionEditMenuInteraction.reloadVisibleMenu()
            self.selectionEditMenuInteraction.updateVisibleMenuPosition(animated: true)
        }
    }

    private func presentTargetMenu(for target: TerminalTapTarget) {
        guard selectionSnapshot.isActive, let anchor = selectionMenuAnchorHandle else { return }
        invalidateSelectionMenu()
        targetSelection = target
        selectionEditMenuInteraction.presentEditMenu(
            with: UIEditMenuConfiguration(identifier: nil, sourcePoint: anchor.center)
        )
    }

    /// A selected path's menu is Preview and Copy; an address's, Open and Copy. Copy takes it as one line.
    private func targetMenu(for target: TerminalTapTarget, surfaceID: UUID) -> UIMenu {
        var actions: [UIMenuElement] = []
        switch target.kind {
        // A local address opens in the drawer's web view, through the server, as a web one does.
        case .preview(let candidate) where candidate.localhostTarget != nil:
            actions.append(UIAction(title: "Open", image: UIImage(systemName: "safari")) { [weak self] _ in
                self?.openTarget(candidate, surfaceID: surfaceID)
            })
        case .preview(let candidate):
            actions.append(UIAction(title: "Preview", image: UIImage(systemName: "eye")) { [weak self] _ in
                self?.openTarget(candidate, surfaceID: surfaceID)
            })
        case .web:
            actions.append(UIAction(title: "Open", image: UIImage(systemName: "safari")) { [weak self] _ in
                self?.openTarget(target.candidate, surfaceID: surfaceID)
            })
        }
        actions.append(UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = target.text
        })
        return UIMenu(children: actions)
    }

    private func presentSelectionCopyMenu(completing link: (CGPoint, GhosttyLongPressSelection)? = nil) {
        guard selectionSnapshot.isActive,
              exactLocalSelectionSurface() != nil,
              let anchor = selectionMenuAnchorHandle
        else { return }
        prepareSelectionMenu(completing: link)
        selectionEditMenuInteraction.presentEditMenu(
            with: UIEditMenuConfiguration(
                identifier: nil,
                sourcePoint: anchor.center
            )
        )
    }

    private var selectionMenuAnchorHandle: GhosttySelectionHandleView? {
        if !endSelectionHandle.isHidden { return endSelectionHandle }
        if !startSelectionHandle.isHidden { return startSelectionHandle }
        return nil
    }

    @objc
    private func handleSurfaceTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !tapMenu.consumesTap() else { return }
        let point = recognizer.location(in: self)
        guard let (surfaceID, surface, container) = visibleSurface(at: point) else { return }

        if selectionSnapshot.isActive,
           let (selectionSurface, _) = exactLocalSelectionSurface() {
            _ = selectionSurface.clearSelection()
            cancelLocalSelectionInteraction()
            return
        }

        // In the overview a tap on another pane only selects it: it never zooms, nor raises the keyboard.
        let shouldShowKeyboard = !projection.isOverview
            || projection.focusedSurfaceID == surfaceID
        let mouseCaptured = isMouseCaptured(surfaceID)
        // A tap that catches a fling only stops it, even over an image.
        if shouldShowKeyboard, container.consumeMomentumCatchTap() == true {
            return
        }
        let localPoint = recognizer.location(in: surface.view)
        let image = surface.image(at: localPoint)
        // Only looked up when it could open: the row text is read from the renderer's state.
        let lit = pressTarget.flatMap { $0.surfaceID == surfaceID ? $0.target : nil }
        pressTarget = nil
        let preview = image == nil && !mouseCaptured && shouldShowKeyboard && onPreviewSelection != nil
            ? (lit ?? surface.tapTarget(at: localPoint)).flatMap { opensOnTap($0) ? $0.candidate : nil } : nil
        presentTapMenu(at: point, mouseCaptured: mouseCaptured, showsKeyboard: shouldShowKeyboard, image, preview)
        for action in GhosttySurfaceTapGesture.actions(
            forLocalPoint: localPoint,
            mouseCaptured: mouseCaptured,
            showsKeyboard: shouldShowKeyboard,
            image: image,
            preview: preview
        ) {
            switch action {
            case .activateInput:
                onSurfaceTap?(surfaceID, true)
            case .focusPane:
                onSurfaceTap?(surfaceID, false)
            case .mousePosition(let position):
                _ = submitMousePosition?(surfaceID, position, [])
            case .mouseButton(let event):
                _ = submitMouseButton?(surfaceID, event)
            case .openImage(let image):
                onImageTap?(surfaceID, image)
            case .openPreview(let candidate):
                openTarget(candidate, surfaceID: surfaceID)
            }
        }
    }

    // MARK: Paths and addresses

    /// Whether a tap opens `target`. The one place that decides which targets the opening gesture opens: paths
    /// and addresses alike.
    private func opensOnTap(_ target: TerminalTapTarget) -> Bool {
        _ = target
        return true
    }

    /// Opens what a tap was on.
    private func openTarget(_ candidate: TerminalPreviewCandidate, surfaceID: UUID) {
        onPreviewSelection?(surfaceID, candidate)
    }

    /// A finger touched down: a path or address under it that a tap would open is kept for the tap, and lights
    /// up with a light tick once the finger rests on it. Not while the pane scrolls: that touch is the scroll's.
    private func pressBegan(at point: CGPoint) {
        endPressHighlight()
        pressTarget = nil
        guard !selectionSnapshot.isActive, onPreviewSelection != nil,
              let (surfaceID, surface, container) = visibleSurface(at: point),
              !projection.isOverview || projection.focusedSurfaceID == surfaceID,
              !isMouseCaptured(surfaceID)
        else { return }
        guard pressFeedbackGate.touchDown(at: point, scrolling: container.isScrolling()) else { return }
        let localPoint = convert(point, to: surface.view)
        guard surface.image(at: localPoint) == nil,
              let target = surface.tapTarget(at: localPoint), opensOnTap(target)
        else { return }
        let frames = surface.frames(of: target).map { surface.view.convert($0, to: self) }
        guard !frames.isEmpty else {
            pressFeedbackGate.end()
            return
        }
        pressTarget = (surfaceID, target)
        let path = UIBezierPath()
        for frame in frames {
            path.append(UIBezierPath(roundedRect: frame.insetBy(dx: -1, dy: 0), cornerRadius: 3))
        }
        pendingPress = (container, path)
        let settle = DispatchWorkItem { [weak self] in self?.lightPress() }
        pressSettle = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + GhosttySurfacePressFeedback.settleDelay, execute: settle)
    }

    /// Lights up the pending press, with its tick, unless it moved off or the pane started scrolling. Whether it lit.
    @discardableResult
    private func lightPress() -> Bool {
        pressSettle?.cancel()
        pressSettle = nil
        guard let (container, path) = pendingPress else { return false }
        guard pressFeedbackGate.light(scrolling: container.isScrolling()) else {
            if !pressFeedbackGate.isLit { pendingPress = nil }
            return false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pressHighlightLayer.path = path.cgPath
        pressHighlightLayer.fillColor = linkColor.withAlphaComponent(0.3).cgColor
        pressHighlightLayer.opacity = 1
        CATransaction.commit()
        pressFeedback.impactOccurred()
        return true
    }

    /// A finger that moves off where it touched down is dragging or scrolling, not tapping.
    private func pressMoved(to point: CGPoint) {
        guard pressFeedbackGate.moved(to: point) else { return }
        pressTarget = nil
        endPressHighlight()
    }

    /// A tap that lifts before the press lit up lights it up as it lifts, so it still shows what it opens.
    private func pressLifted() {
        guard !pressFeedbackGate.isLit, lightPress() else { return }
        pressFlashUntil = CACurrentMediaTime() + 0.1
    }

    /// The touch is over: the highlight fades, after a lift's flash has shown.
    private func pressEnded() {
        let flash = pressFlashUntil - CACurrentMediaTime()
        guard flash > 0 else {
            endPressHighlight()
            return
        }
        pressSettle?.cancel()
        pressSettle = nil
        pendingPress = nil
        pressFeedbackGate.end()
        let fade = DispatchWorkItem { [weak self] in self?.endPressHighlight() }
        pressSettle = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + flash, execute: fade)
    }

    private func endPressHighlight() {
        pressSettle?.cancel()
        pressSettle = nil
        pendingPress = nil
        pressFlashUntil = 0
        pressFeedbackGate.end()
        guard pressHighlightLayer.opacity > 0 else { return }
        pressHighlightLayer.opacity = 0
    }

    @objc
    private func handleSurfacePan(_ recognizer: UIPanGestureRecognizer) {
        guard let phase = GhosttySurfacePanGesture.Phase(recognizer.state) else { return }

        if phase == .began {
            resetActivePanState()
        }
        defer { resetActivePanStateIfEnded(phase) }
        if phase == .ended || phase == .cancelled, horizontalPan.isDragging {
            // Lifted, a sideways drag of a wide window glides on as a scroll view does, or springs back from past
            // an end; a cancelled one only springs back.
            let velocity = phase == .ended ? recognizer.velocity(in: self).x : 0
            horizontalPan.endDrag(velocity: velocity, at: CACurrentMediaTime())
            return
        }

        guard let (_, _, container) = visibleSurface(at: recognizer.location(in: self))
        else { return }

        if longPressOriginalPoint != nil {
            return
        }

        let translation = recognizer.translation(in: self)
        let wasLocked = activePanAxis != nil
        let pans = GhosttySurfacePanGesture.horizontalDragPans(widthFactor: widthFactor)
        activePanAxis = GhosttySurfacePanGesture.axis(
            forTranslation: translation,
            currentAxis: activePanAxis,
            allowsDiagonal: pans
        )
        guard activePanAxis == .horizontal || activePanAxis == .both else { return }
        if pans {
            // A wide window pans by the finger's movement since the last change, one to one and past an end by a
            // rubber band. It takes one finger (`maximumNumberOfTouches`), and never begins during a pinch. The
            // pane's own scroll takes the drag's rise and fall meanwhile, with its own momentum, as a map pans.
            if !wasLocked {
                horizontalPan.beginDrag(viewWidth: bounds.width)
            }
            horizontalPan.drag(by: translation.x, at: CACurrentMediaTime())
            recognizer.setTranslation(.zero, in: self)
        } else {
            routeHorizontalNavigation(
                translation: translation,
                velocity: recognizer.velocity(in: self)
            )
        }
    }

    private func routeHorizontalNavigation(translation: CGPoint, velocity: CGPoint) {
        guard projection.canNavigateWindows,
              let direction = GhosttySurfacePanGesture.windowNavigationDirection(
                forTranslation: translation,
                velocity: velocity,
                axis: .horizontal,
                didNavigate: didNavigateForActivePan
              )
        else { return }

        didNavigateForActivePan = true
        onWindowSwipe?(direction.runtimeSelectionDirection)
    }

    @objc
    private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch pinchZoomGesture.action(
            for: recognizer.state,
            scale: recognizer.scale,
            isZoomed: projection.isServerZoomed,
            resizesText: onTextPinch != nil
        ) {
        case .stopGlide:
            horizontalPan.catchMomentum()
        case let .resizeText(scale):
            holdFitForTextPinch()
            onTextPinch?(.changed(scale: scale))
        case .endTextResize:
            onTextPinch?(.ended)
            releaseTextPinchFit(after: Self.textPinchFitHold)
        case let .zoom(zoomIn):
            onPinchZoom?(zoomIn)
        case nil:
            break
        }
    }

    /// How long the panes keep the pinch's fit scale after it ends when tmux's grid doesn't change.
    private static let textPinchFitHold: TimeInterval = 2

    private func holdFitForTextPinch() {
        textPinchFitRelease?.cancel()
        textPinchFitRelease = nil
        guard textPinchFit == nil, let grid = projection.windowGrid else { return }
        textPinchFit = (lastFitScale, grid)
    }

    private func releaseTextPinchFit(after delay: TimeInterval) {
        textPinchFitRelease?.cancel()
        let release = DispatchWorkItem { [weak self] in
            guard let self, self.textPinchFit != nil else { return }
            self.textPinchFit = nil
            self.textPinchFitRelease = nil
            self.setNeedsLayout()
        }
        textPinchFitRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: release)
    }

    private func resetActivePanStateIfEnded(_ phase: GhosttySurfacePanGesture.Phase) {
        if phase == .ended || phase == .cancelled {
            resetActivePanState()
        }
    }

    private func resetActivePanState() {
        activePanAxis = nil
        didNavigateForActivePan = false
    }

    private func exactLocalSelectionSurface()
        -> (GhosttyManagedSurface, GhosttyKitControlSurface)? {
        guard let recordedSurface = projectedLocalSelectionSurface(),
              let recordedControl = localSelectionControlSurface,
              recordedSurface.controlSurface === recordedControl
        else { return nil }
        return (recordedSurface, recordedControl)
    }

    private func projectedLocalSelectionSurface() -> GhosttyManagedSurface? {
        guard let recordedSurface = localSelectionSurface, isShown(recordedSurface) else { return nil }
        return recordedSurface
    }

    /// The surface is still the one this viewport shows for its pane.
    private func isShown(_ surface: GhosttyManagedSurface) -> Bool {
        shownContainer(for: surface.id) != nil
            && surfaceLookup.managedSurface(for: surface.id) === surface
            && surface.view.isDescendant(of: self)
    }

    private func cancelArrowGesture() {
        _ = trackpadDriver?.cancel(owner: self)
        arrowSurface = nil
    }

    @objc
    private func handleArrowRegrip(_ recognizer: UILongPressGestureRecognizer) {
        guard let driver = trackpadDriver else { return }
        let point = recognizer.location(in: nil)
        switch recognizer.state {
        case .began:
            driver.regrip(owner: self, at: point)
        case .changed:
            driver.update(owner: self, at: point)
        case .ended:
            driver.end(owner: self)
        case .cancelled, .failed:
            cancelArrowGesture()
        case .possible:
            break
        @unknown default:
            cancelArrowGesture()
        }
    }

    private func refreshLocalSelectionGeometry() {
        guard let surface = projectedLocalSelectionSurface() else {
            cancelLocalSelectionInteraction()
            return
        }
        localSelectionControlSurface = surface.controlSurface
        // Output during neutral/steering must not resurrect an older selection.
        guard longPressOriginalPoint == nil, selectionSnapshot.isActive else { return }
        applySelectionOutcome(surface.selectionSnapshot(), presentMenu: false)
    }

    private func reconcileLocalSelectionAfterLongPress() {
        longPressOriginalPoint = nil
        guard let surface = projectedLocalSelectionSurface() else {
            cancelLocalSelectionInteraction()
            return
        }
        localSelectionControlSurface = surface.controlSurface
        applySelectionOutcome(
            surface.selectionSnapshot(),
            presentMenu: false
        )
    }

    private func restoreLocalSelectionIfPresent() {
        guard localSelectionSurface == nil,
              let surfaceID = projection.focusedSurfaceID,
              shownContainer(for: surfaceID) != nil,
              let surface = surfaceLookup.managedSurface(for: surfaceID),
              surface.view.isDescendant(of: self),
              case .snapshot(let snapshot) = surface.selectionSnapshot(),
              snapshot.isActive
        else { return }

        localSelectionSurface = surface
        localSelectionControlSurface = surface.controlSurface
        previewSelectionContext.selectionDidChange()
        surface.onLocalSelectionGeometryChange = { [weak self] in
            self?.refreshLocalSelectionGeometry()
        }
        selectionSnapshot = snapshot
        layoutSelectionHandles()
    }

    private func applySelectionOutcome(
        _ outcome: GhosttyLocalSelectionOutcome,
        presentMenu: Bool
    ) {
        guard case .snapshot(let snapshot) = outcome else {
            cancelLocalSelectionInteraction()
            return
        }
        selectionSnapshot = snapshot
        guard selectionSnapshot.isActive else {
            cancelLocalSelectionInteraction()
            return
        }
        layoutSelectionHandles()
        if presentMenu { presentSelectionCopyMenu() }
    }

    private func cancelLocalSelectionInteraction() {
        invalidateSelectionMenu()
        targetSelection = nil
        localSelectionSurface?.onLocalSelectionGeometryChange = nil
        selectionEditMenuInteraction.dismissMenu()
        localSelectionSurface = nil
        localSelectionControlSurface = nil
        longPressOriginalPoint = nil
        selectionSnapshot = .inactive
        previewSelectionContext.selectionDidChange()
        startSelectionHandle.isHidden = true
        endSelectionHandle.isHidden = true
    }

    private func makeSelectionHandle(
        endpoint: ghostty_terminal_surface_selection_endpoint_e
    ) -> GhosttySelectionHandleView {
        let handle = GhosttySelectionHandleView(endpoint: endpoint)
        handle.isHidden = true
        handle.addGestureRecognizer(UIPanGestureRecognizer(
            target: self,
            action: #selector(handleSelectionEndpointPan(_:))
        ))
        return handle
    }

    @objc
    private func handleSelectionEndpointPan(_ recognizer: UIPanGestureRecognizer) {
        guard let handle = recognizer.view as? GhosttySelectionHandleView,
              let (surface, _) = exactLocalSelectionSurface()
        else {
            cancelLocalSelectionInteraction()
            return
        }
        if recognizer.state == .began {
            invalidateSelectionMenu()
            targetSelection = nil
            previewSelectionContext.selectionDidChange()
            selectionEditMenuInteraction.dismissMenu()
        }
        if recognizer.state == .changed {
            applySelectionOutcome(
                surface.setSelectionEndpoint(
                    handle.endpoint,
                    at: recognizer.location(in: surface.view)
                ),
                presentMenu: false
            )
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
            presentSelectionCopyMenu()
        }
    }

    private func layoutSelectionHandles() {
        guard selectionSnapshot.isActive,
              let (surface, _) = exactLocalSelectionSurface()
        else {
            startSelectionHandle.isHidden = true
            endSelectionHandle.isHidden = true
            return
        }
        // Handles sit on the pane's cells, so they move with the pane, never animated.
        UIView.performWithoutAnimation {
            position(startSelectionHandle, surface: surface)
            position(endSelectionHandle, surface: surface)
        }
    }

    private func position(
        _ handle: GhosttySelectionHandleView,
        surface: GhosttyManagedSurface
    ) {
        let isStart = handle.endpoint == GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_START
        let rect = isStart ? selectionSnapshot.start : selectionSnapshot.end
        guard let rect else {
            handle.isHidden = true
            return
        }
        let anchor = isStart
            ? CGPoint(x: rect.minX, y: rect.minY)
            : CGPoint(x: rect.maxX, y: rect.maxY)
        let rawCenter = surface.view.convert(anchor, to: self)
        let inset = handle.bounds.width / 2
        handle.center = CGPoint(
            x: min(max(rawCenter.x, bounds.minX + inset), bounds.maxX - inset),
            y: min(max(rawCenter.y, bounds.minY + inset), bounds.maxY - inset)
        )
        handle.isHidden = false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === panRecognizer || otherGestureRecognizer === panRecognizer else {
            return false
        }
        return gestureRecognizer is UIPanGestureRecognizer &&
            otherGestureRecognizer is UIPanGestureRecognizer
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        // A touch stops a wide window gliding sideways, as a scroll view's content stops under a finger.
        if gestureRecognizer === panRecognizer { horizontalPan.catchMomentum() }
        guard let touchedView = touch.view else { return true }
        // A touch on a resize handle is the handle's own drag, not a tap, swipe or selection.
        return !touchedView.isDescendant(of: resizeHandlesView)
            && !touchedView.isDescendant(of: startSelectionHandle)
            && !touchedView.isDescendant(of: endSelectionHandle)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === arrowRegripRecognizer {
            return trackpadDriver?.canRegrip(owner: self) == true
        }
        guard gestureRecognizer === panRecognizer else { return true }
        if pinchRecognizer.state == .began || pinchRecognizer.state == .changed { return false }
        // A wide window pans wherever the finger goes, so any drag begins its pan, a plainly vertical one too.
        if GhosttySurfacePanGesture.horizontalDragPans(widthFactor: widthFactor) { return true }
        return projection.canNavigateWindows && GhosttySurfacePanGesture.surfaceContainerPanShouldBegin(
            topLevelCount: projection.windowCount,
            velocity: panRecognizer.velocity(in: self)
        )
    }

    /// The container showing `surfaceID`'s terminal.
    private func shownContainer(for surfaceID: UUID) -> GhosttyPaneScrollContainerView? {
        guard projection.panes.contains(where: { $0.id == surfaceID && $0.visibleFrame != nil }) else { return nil }
        return containersBySurfaceID[surfaceID]
    }

    /// The surface a touch at `point` reaches.
    private func visibleSurface(
        at point: CGPoint
    ) -> (UUID, GhosttyManagedSurface, GhosttyPaneScrollContainerView)? {
        for pane in projection.panes.reversed() where pane.visibleFrame != nil {
            guard let container = containersBySurfaceID[pane.id],
                  container.frame.contains(point),
                  let surface = surfaceLookup.managedSurface(for: pane.id),
                  surface.rendererIsAvailable
            else { continue }
            return (pane.id, surface, container)
        }
        return nil
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        _ = interaction
        _ = configuration
        _ = suggestedActions
        guard selectionSnapshot.isActive,
              let (selectedSurface, _) = exactLocalSelectionSurface(),
              selectionMenuAnchorHandle != nil
        else { return nil }
        if let targetSelection {
            return targetMenu(for: targetSelection, surfaceID: selectedSurface.id)
        }

        // Link and Preview actions use a known embedded destination immediately. Plain-text targets
        // require completed backend text; ordinary Copy always keeps the backend's selected-text semantics.
        let linkSelection = preparedSelection.flatMap { isCurrent($0.context) ? $0 : nil }
            ?? selectionMenuContext().flatMap { context -> (context: SelectionMenuContext, text: String)? in
                guard context.explicitTarget != nil else { return nil }
                return (context, context.visibleText)
            }
        var actions: [UIMenuElement] = []
        if onPreviewSelection != nil, let prepared = linkSelection,
           let candidate = prepared.context.preview.candidate(for: prepared.text) {
            let context = prepared.context
            // Preview what this action names: the selection must still read the same when tapped.
            actions.append(UIAction(title: "Preview", image: UIImage(systemName: "eye")) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent(context) else { return }
                    let currentText = context.explicitTarget != nil
                        ? context.visibleText : await self.menuSelectionText(for: context)
                    guard let text = currentText, self.isCurrent(context),
                          context.preview.candidate(for: text) == candidate
                    else { return }
                    self.onPreviewSelection?(context.surface.id, candidate)
                }
            })
        } else if let prepared = linkSelection,
                  let url = TerminalExternalLink.url(selection: prepared.text, explicitTarget: prepared.context.explicitTarget) {
            let context = prepared.context
            // Keep the destination advertised by this action, including its path, query and fragment.
            actions.append(UIAction(title: "Open Link", image: UIImage(systemName: "safari")) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent(context) else { return }
                    let currentText = context.explicitTarget != nil
                        ? context.visibleText : await self.menuSelectionText(for: context)
                    guard let text = currentText, self.isCurrent(context),
                          TerminalExternalLink.url(selection: text, explicitTarget: context.explicitTarget) == url
                    else { return }
                    _ = await UIApplication.shared.open(url)
                }
            })
        }
        if let prepared = linkSelection, let target = prepared.context.explicitTarget {
            let context = prepared.context
            actions.append(UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { [weak self] _ in
                guard let self, self.isCurrent(context) else { return }
                UIPasteboard.general.string = target
            })
        }
        actions.append(
            UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let (surface, _) = self?.exactLocalSelectionSurface(),
                      let source = self?.selectionSource
                else { return }
                // The backend reads the text where it keeps the pane's history, which can take a reply
                // from its server.
                Task { @MainActor in
                    guard let text = await source.readText(surface.id, true), !text.isEmpty else { return }
                    UIPasteboard.general.string = text
                }
            }
        )
        return UIMenu(children: actions)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        // Menu dismissal must not cancel the separate validation of an Open tap.
        selectionMenuPreparation?.cancel()
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        _ = interaction
        _ = configuration
        return selectionMenuAnchorHandle?.frame ?? .zero
    }
}

// The tap menu's Select (`GhosttyTerminalTapMenu`), here for the selection's private state.
extension GhosttyCompositeViewportContainerView {
    /// The word at `point` is selected, as a long press with no link under it selects it, with its copy menu.
    func selectWord(at point: CGPoint) {
        guard let (_, surface, _) = visibleSurface(at: point) else { return }
        cancelLocalSelectionInteraction()
        localSelectionSurface = surface
        localSelectionControlSurface = surface.controlSurface
        surface.onLocalSelectionGeometryChange = { [weak self] in self?.refreshLocalSelectionGeometry() }
        let local = convert(point, to: surface.view)
        previewSelectionContext.selectionDidChange()
        applySelectionOutcome(surface.selectWord(at: local), presentMenu: false)
        presentSelectionCopyMenu(completing: (local, .word))
    }
}

private final class GhosttySelectionHandleView: UIView {
    static let hitTargetSize: CGFloat = 44
    let endpoint: ghostty_terminal_surface_selection_endpoint_e

    init(endpoint: ghostty_terminal_surface_selection_endpoint_e) {
        self.endpoint = endpoint
        super.init(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
        backgroundColor = VoiceMuxAccent.uiFill
        layer.borderColor = VoiceMuxAccent.uiOnFill.cgColor
        layer.borderWidth = 1
        layer.cornerRadius = 9
        // Where UI tests find each end of the selection.
        accessibilityIdentifier = endpoint == GHOSTTY_TERMINAL_SURFACE_SELECTION_ENDPOINT_START
            ? "terminal.selection.start" : "terminal.selection.end"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        _ = event
        let inset = (Self.hitTargetSize - bounds.width) / 2
        return bounds.insetBy(dx: -inset, dy: -inset).contains(point)
    }
}

private extension CGPoint {
    func squaredDistance(to other: CGPoint) -> CGFloat {
        let dx = x - other.x
        let dy = y - other.y
        return dx * dx + dy * dy
    }
}

private extension GhosttySurfacePanGesture.WindowNavigationDirection {
    var runtimeSelectionDirection: GhosttyRuntimeSelectionDirection {
        switch self {
        case .previous: .previous
        case .next: .next
        }
    }
}

/// Lines on a grid's canvas (`GhosttyPaneLine.draw`), in a view of their own that its host places at the canvas
/// of `GhosttyCompositeViewportLayout`, which the grid alone sizes. The terminal area's size animates as the
/// keyboard comes up or goes down, and Core Animation scales a layer's drawing to its bounds through such an
/// animation, so lines drawn into the area's own layer would stretch over the panes, which are laid out without
/// animation. The canvas keeps its place through the animation, and this view's geometry never animates.
final class GhosttyPaneLinesUIView: UIView {
    /// The colours of the inks the backend leaves to the app: the theme's separator and the app's accent.
    struct Inks: Equatable {
        var separator: UIColor
        var focus: UIColor

        func color(of ink: GhosttyPaneLine.Ink) -> UIColor {
            switch ink {
            case .separator:
                separator
            case .focus:
                focus
            case .color(let red, let green, let blue):
                UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
            }
        }
    }

    private var lines: [GhosttyPaneLine] = []
    private var layout: GhosttyCompositeViewportLayout?
    private var inks = Inks(separator: .clear, focus: .clear)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(lines: [GhosttyPaneLine], layout: GhosttyCompositeViewportLayout?, inks: Inks) {
        guard lines != self.lines || layout != self.layout || inks != self.inks else { return }
        self.lines = lines
        self.layout = layout
        self.inks = inks
        setNeedsDisplay()
    }

    override func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
        switch event {
        case "bounds", "position":
            NSNull()
        default:
            super.action(for: layer, forKey: event)
        }
    }

    override func draw(_ rect: CGRect) {
        guard let layout, let context = UIGraphicsGetCurrentContext() else { return }
        // The lines are laid out from the area's origin; the view sits at the canvas's.
        context.translateBy(x: -layout.origin.x, y: -layout.origin.y)
        GhosttyPaneLine.draw(lines, in: context, layout: layout, scale: paneDisplayScale) { ink in
            inks.color(of: ink).cgColor
        }
    }
}

#if DEBUG
/// A point UI tests read. Its value is worked out only when a test reads it, so the rows and the log it describes
/// cost nothing between reads.
final class GhosttyTestingProbeView: UIView {
    private let value: () -> String

    init(identifier: String, label: String, value: @escaping () -> String) {
        self.value = value
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = identifier
        accessibilityLabel = label
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var accessibilityValue: String? {
        get { value() }
        set {}
    }
}
#endif

/// The focused pane's outline (`GhosttyPaneOutline.Stroke`), stroked over the screen it is laid out on.
final class GhosttyPaneOutlineUIView: UIView {
    private let shape = CAShapeLayer()
    private var stroke: GhosttyPaneOutline.Stroke?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        shape.fillColor = nil
        shape.lineWidth = GhosttyPaneOutline.width
        shape.lineJoin = .miter
        layer.addSublayer(shape)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(stroke: GhosttyPaneOutline.Stroke?, color: UIColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.strokeColor = color.cgColor
        if stroke != self.stroke {
            self.stroke = stroke
            shape.path = stroke?.path
        }
        CATransaction.commit()
    }

    override func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
        switch event {
        case "bounds", "position":
            NSNull()
        default:
            super.action(for: layer, forKey: event)
        }
    }
}

private extension UIView {
    /// The scale the panes' cells and lines are laid out on, so the two meet on the same pixels: the window's
    /// screen's, or the main screen's before the view is in a window.
    var paneDisplayScale: CGFloat {
        max(window?.screen.scale ?? UIScreen.main.scale, 1)
    }
}

extension GhosttyPaneLine {
    /// Draws `lines` on `layout`'s grid, inside its canvas, each on whole pixels of `scale` and at least one
    /// pixel wide, so lines of one width are all equally crisp: in order, so a later line draws over an
    /// earlier one, and a run of lines in one ink as one fill.
    static func draw(
        _ lines: [GhosttyPaneLine],
        in context: CGContext,
        layout: GhosttyCompositeViewportLayout,
        scale: CGFloat,
        color: (Ink) -> CGColor
    ) {
        let canvas = CGRect(origin: layout.origin, size: layout.canvasSize)
        context.setAllowsAntialiasing(false)
        context.setShouldAntialias(false)
        var start = lines.startIndex
        while start < lines.endIndex {
            let ink = lines[start].ink
            let end = lines[start...].firstIndex { $0.ink != ink } ?? lines.endIndex
            let path = CGMutablePath()
            for line in lines[start..<end] {
                if let frame = line.pixelFrame(origin: layout.origin, cellSize: layout.cellSize, canvas: canvas, scale: scale) {
                    path.addRect(frame)
                }
            }
            context.setFillColor(color(ink))
            context.addPath(path)
            context.fillPath()
            start = end
        }
    }

    /// The line's frame on whole pixels, inside `canvas`, or nil when none of it is.
    func pixelFrame(origin: CGPoint, cellSize: CGSize, canvas: CGRect, scale: CGFloat) -> CGRect? {
        let clipped = frame(origin: origin, cellSize: cellSize).intersection(canvas)
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        let pixelAligned = CGRect(
            x: (clipped.minX * scale).rounded() / scale,
            y: (clipped.minY * scale).rounded() / scale,
            width: max((clipped.width * scale).rounded() / scale, 1 / scale),
            height: max((clipped.height * scale).rounded() / scale, 1 / scale)
        ).intersection(canvas)
        guard !pixelAligned.isNull, !pixelAligned.isEmpty else { return nil }
        return pixelAligned
    }
}
