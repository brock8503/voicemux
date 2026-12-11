import CoreGraphics
import Foundation
import GhosttyKit

enum GhosttyTerminalActionOutcome: Equatable, Sendable {
    case queued
    case missingTarget(GhosttyTerminalActionMissingTarget)

    var isHandled: Bool {
        switch self {
        case .queued:
            true
        case .missingTarget:
            false
        }
    }

    var isQueued: Bool {
        self == .queued
    }
}

struct GhosttyTerminalCommandFailureEvent: Equatable {
    let token: UInt64
    let message: String
}

/// The status overlay's notice: a failed command, which is also an event the screen reacts to once, or
/// something a program did that the user should know, such as a copy. The overlay shows one at a time,
/// for its time, until a newer one replaces it.
@MainActor
final class GhosttyTerminalNotice {
    /// How long a failure stays on screen.
    nonisolated static let failureDuration: Duration = .seconds(4)

    private struct Shown {
        let token: UInt64
        let message: String
        let isFailure: Bool
    }

    private(set) var event: GhosttyTerminalCommandFailureEvent?
    private var shown: Shown?
    private var lastToken: UInt64 = 0
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    var failureMessage: String? {
        shown.flatMap { $0.isFailure ? $0.message : nil }
    }

    var informationMessage: String? {
        shown.flatMap { $0.isFailure ? nil : $0.message }
    }

    func presentFailure(_ message: String) {
        let token = show(message, isFailure: true, for: Self.failureDuration)
        event = GhosttyTerminalCommandFailureEvent(token: token, message: message)
        onChange()
    }

    func presentInformation(_ message: String, for duration: Duration) {
        show(message, isFailure: false, for: duration)
        onChange()
    }

    @discardableResult
    private func show(_ message: String, isFailure: Bool, for duration: Duration) -> UInt64 {
        lastToken &+= 1
        let token = lastToken
        shown = Shown(token: token, message: message, isFailure: isFailure)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, self.shown?.token == token else { return }
            self.shown = nil
            self.onChange()
        }
        return token
    }
}

enum GhosttyAppLifecyclePhase: Equatable {
    case active
    case inactive
    case background
}

@MainActor
protocol GhosttyTerminalRenderingModeling: ObservableObject {
    var terminalScreenPresentationProjection: GhosttyTerminalScreenPresentationProjection { get }
    var terminalInteractionProjection: GhosttyTerminalInteractionProjection { get }
    var terminalManagedSurfaceLookup: GhosttyManagedSurfaceLookup { get }
    var commandFailureEvent: GhosttyTerminalCommandFailureEvent? { get }
    var stateTraceLabel: String { get }

    func prepareInitialViewport(
        size: CGSize,
        scale: CGFloat,
        claimActiveViewport: Bool
    )

    /// Host hint that the terminal viewport is (not) in its settled
    /// shape — false while a transient overlay (software keyboard) is
    /// changing the layout. Engines use it to decide which reported
    /// viewport is safe to carry into a reconnect.
    func setViewportStabilityHint(stable: Bool)

    /// How far the keyboard, and what rides on it, covers this screen's terminal past its usual chrome, while the
    /// screen is in front (`GhosttyTerminalCoverModel.paneCover`): 0 with the keyboard down or behind. Only a
    /// full-screen program's rows follow it (`TmuxClientSizePolicy.usesAltRows`).
    func noteBottomCover(_ points: CGFloat)

    /// Where this terminal shows `target` (an agent's tmux pane or window id), for the agent's
    /// highlight; nil when it isn't in this session.
    func agentHighlightRegion(for target: AgentApprovalTarget) -> AgentHighlightRegion?
}

extension GhosttyTerminalRenderingModeling {
    func agentHighlightRegion(for target: AgentApprovalTarget) -> AgentHighlightRegion? { nil }
    func noteBottomCover(_ points: CGFloat) {}

    func prepareInitialViewport(size: CGSize, scale: CGFloat) {
        prepareInitialViewport(
            size: size,
            scale: scale,
            claimActiveViewport: false
        )
    }
}

@MainActor
protocol GhosttyTerminalInputModeling: ObservableObject {
    /// tmux's prefix key (Ctrl+B) is held briefly so Ctrl+B [ can open tmux's copy mode.
    var holdsTmuxPrefixKey: Bool { get }

    /// The server's prefix keys and prefix table, once read; nil holds only Ctrl+B, for Ctrl+B [.
    var tmuxKeyTable: TmuxPrefixKeyTable? { get }

    /// The surface the focused input operations reach now, by the same checks they make; nil while
    /// they would refuse input. The keyboard's unfinished composition belongs to it.
    var focusedInputSurfaceID: UUID? { get }

    @discardableResult
    func sendInputToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult

    @discardableResult
    func sendPasteToFocusedSurface(_ text: String) -> FocusedTerminalInputSubmissionResult

    @discardableResult
    func sendPaste(_ text: String, to surfaceID: UUID) -> FocusedTerminalInputSubmissionResult

    func sendPasteAwaitingCommandCompletion(_ text: String, to surfaceID: UUID) async -> Bool

    @discardableResult
    func sendKeyEvent(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) -> FocusedTerminalInputSubmissionResult

    func sendKeyEventAwaitingCommandCompletion(
        _ event: GhosttySurfaceKeyEvent,
        to surfaceID: UUID
    ) async -> Bool

    @discardableResult
    func sendKeyEventToFocusedSurface(_ event: GhosttySurfaceKeyEvent) -> FocusedTerminalInputSubmissionResult

    func isMouseCaptured(for surfaceID: UUID) -> Bool

    @discardableResult
    func sendMouseButton(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseButtonEvent
    ) -> GhosttyMouseInputSubmissionOutcome

    @discardableResult
    func sendMousePosition(
        to surfaceID: UUID,
        _ position: CGPoint,
        mods: GhosttySurfaceKeyEvent.Mods
    ) -> GhosttyMouseInputSubmissionOutcome

    @discardableResult
    func sendMouseScroll(
        to surfaceID: UUID,
        _ event: GhosttySurfaceMouseScrollEvent
    ) -> GhosttyMouseInputSubmissionOutcome

    /// The text the pane's selection copies, from wherever the backend keeps the pane's history; nil
    /// when there is none to copy.
    /// Optional menu inspection is quiet; an explicit Copy keeps its normal failure notice.
    func selectedText(in surfaceID: UUID, reportResult: Bool) async -> String?

    /// Grows a long-press selection to the backend's visible link regions when it knows more.
    /// True authorizes destination inspection. False means incomplete, failed or stale; a valid
    /// visible expansion can still have been applied for Copy, so refresh selection geometry either way.
    func completeLinkSelection(
        in surfaceID: UUID,
        at point: CGPoint,
        selected: GhosttyLongPressSelection
    ) async -> Bool
}

extension GhosttyTerminalInputModeling {
    func selectedText(in surfaceID: UUID) async -> String? {
        await selectedText(in: surfaceID, reportResult: true)
    }
}

/// What a long-press selected from a pane's terminal.
enum GhosttyLongPressSelection: Equatable, Sendable {
    /// An OSC 8 link, whose id marks every cell of it, so the terminal has all of it.
    case explicitLink
    /// Text the terminal's link patterns matched.
    case link
    /// The word at the press, where no link matched.
    case word
}

@MainActor
protocol GhosttyTerminalActionModeling: ObservableObject {
    func reclaimActiveTmuxViewport()

    func claimActiveTmuxViewportIfNeeded()

    func refreshPaneMetadata(inTopLevel id: UUID)

    @discardableResult
    func focusPane(_ id: UUID) -> GhosttyTerminalActionOutcome

    @discardableResult
    func focusTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome

    @discardableResult
    func focusAdjacentTopLevel(
        _ direction: GhosttyRuntimeSelectionDirection
    ) -> GhosttyTerminalActionOutcome

    @discardableResult
    func createTopLevel() -> GhosttyTerminalActionOutcome

    @discardableResult
    func splitFocusedPane(
        _ direction: ghostty_action_split_direction_e
    ) -> GhosttyTerminalActionOutcome

    @discardableResult
    func setFocusedPaneZoomed(_ zoomed: Bool) -> GhosttyTerminalActionOutcome

    /// A pinch on the active window: in zooms its selected pane as the user's own zoom, out unzooms it
    /// to the overview. tmux only.
    @discardableResult
    func pinchZoom(_ zoomIn: Bool) -> GhosttyTerminalActionOutcome

    /// Sets pane `id`'s width or height to `cells`, moving its border with the next pane.
    @discardableResult
    func resizePane(_ id: UUID, axis: GhosttyPaneResizeAxis, cells: UInt32) -> GhosttyTerminalActionOutcome

    @discardableResult
    func closePane(_ id: UUID) -> GhosttyTerminalActionOutcome

    @discardableResult
    func closeTopLevel(_ id: UUID) -> GhosttyTerminalActionOutcome

    /// Moves pane `id` beside pane `target`, into `target`'s window.
    @discardableResult
    func joinPane(_ id: UUID, beside target: UUID) -> GhosttyTerminalActionOutcome

    /// How many pane moves tmux has refused; it rises with each, so a watcher can tell its own move failed.
    var paneMoveFailures: Int { get }

    /// Splits window `id`'s active pane, whichever window is on screen.
    @discardableResult
    func splitTopLevel(_ id: UUID, direction: ghostty_action_split_direction_e) -> GhosttyTerminalActionOutcome

    /// Lays window `id`'s panes out in one of tmux's presets.
    @discardableResult
    func selectLayout(_ id: UUID, _ layout: TmuxSessionController.LayoutPreset) -> GhosttyTerminalActionOutcome

    /// Gives window `id` number `toIndex`, which no window has.
    @discardableResult
    func moveTopLevel(_ id: UUID, toIndex: Int) -> GhosttyTerminalActionOutcome

    /// Trades the numbers of windows `id` and `other`.
    @discardableResult
    func swapTopLevels(_ id: UUID, with other: UUID) -> GhosttyTerminalActionOutcome

    /// Rename is offered only for projections with a rename field.
    @discardableResult
    func renameTopLevel(_ id: UUID, to name: String) -> Bool

    @discardableResult
    func renamePane(_ id: UUID, to name: String) -> Bool

    /// Renames the session on screen and returns the name tmux gave it; nil, with a notice, if tmux refused.
    func renameSession(to name: String) async -> String?

    /// How many other clients are attached to the session on screen; nil if tmux didn't say.
    func otherClientCount() async -> Int?

    /// Detaches the session's other clients one by one, never every client of the server.
    func detachOtherClients() async

    /// Kills the session on screen: true once it is gone, false, with a notice, while it lives on.
    func closeSession() async -> Bool

    @discardableResult
    func enterFocusedTmuxCopyMode() -> GhosttyTerminalActionOutcome

    /// A prefix-table binding's commands, already allowed by `TmuxBindingAction.plan`.
    func runTmuxBindingCommands(_ commands: [String]) -> GhosttyTerminalActionOutcome
    func presentTmuxBindingRefusal(_ message: String)
    func toggleFocusedPaneZoom() -> GhosttyTerminalActionOutcome
    func focusedPaneCloseRequest() -> GhosttyBindingCloseRequest?
    func focusedWindowCloseRequest() -> GhosttyBindingCloseRequest?

    // MARK: Topology action interaction effects

    func createTopLevelInteractionEffect() -> GhosttyTopologyActionInteractionEffect
    func splitFocusedPaneInteractionEffect() -> GhosttyTopologyActionInteractionEffect
    func splitTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect
    func closeTopLevelInteractionEffect(_ id: UUID) -> GhosttyTopologyActionInteractionEffect
    func closePaneInteractionEffect(
        _ id: UUID,
        inTopLevel topLevelID: UUID
    ) -> GhosttyTopologyActionInteractionEffect
}

extension GhosttyTerminalActionModeling {
    /// The menu's window Move: to a free number, or swapped with the window that has it.
    @discardableResult
    func moveTopLevel(_ id: UUID, _ move: TerminalNavigationWindowMove) -> GhosttyTerminalActionOutcome {
        switch move {
        case .toIndex(let index): moveTopLevel(id, toIndex: index)
        case .swap(let other): swapTopLevels(id, with: other)
        }
    }
}

/// What the screen calls its top-level groups of panes: a tmux window.
struct GhosttyTopLevelNoun: Equatable, Sendable {
    let singular: String
    let plural: String

    static let window = GhosttyTopLevelNoun(singular: "Window", plural: "Windows")
}

@MainActor
protocol GhosttyTerminalSelectionModeling: ObservableObject {
    var topLevelNoun: GhosttyTopLevelNoun { get }
    /// Whether the screen shows its window's panes at once: the breadcrumb's pane segment, the overview's
    /// selection, pinch and resize handles. tmux only.
    var supportsPaneOverview: Bool { get }

    // MARK: Selection sheets

    func paneCount(topLevelID: UUID) -> Int
    func windowSelectionSheetRenderProjection() -> GhosttyWindowSelectionSheetRenderProjection
    func paneSelectionSheetRenderProjection(
        topLevelID: UUID
    ) -> GhosttyPaneSelectionSheetRenderProjection
}

/// The model surface `GhosttySurfaceScreen` renders against: projections of
/// terminal readiness/topology, focused-surface input routing, tmux topology
/// actions, and the selection-sheet/preview plumbing.
///
/// The tmux session stack implements it (`TmuxTerminalScreenAdapter`). The
/// screen owns presentation behavior only; everything engine-specific flows
/// through this boundary.
@MainActor
protocol GhosttyTerminalScreenModeling:
    GhosttyTerminalRenderingModeling,
    GhosttyTerminalInputModeling,
    GhosttyTerminalActionModeling,
    GhosttyTerminalSelectionModeling
{}

/// A close a key binding asks for (`confirm-before kill-pane`), with the confirmation the menu shows for it.
struct GhosttyBindingCloseRequest: Equatable, Identifiable {
    enum Target: Equatable {
        case pane(UUID, topLevelID: UUID)
        case topLevel(UUID)
    }

    let id = UUID()
    let target: Target
    let confirmation: GhosttyCloseConfirmation
}
