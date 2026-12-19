import Combine
import Foundation
import GhosttyKit

/// The screen model for tmux workspaces: owns one GhosttyKitRuntime and one
/// TmuxTerminalSession per session, connects through the app's
/// prepared-transport pooling, and reports the domain `TerminalRuntimeState`
/// that the root model reduces (badges, auto-reconnect).
@MainActor
final class TmuxScreenModel: ObservableObject {
    typealias TransportFactory = @MainActor (SessionTarget) -> any TmuxControlTransport

    let target: SessionTarget
    let sessionInstanceID: UUID

    /// Presents this session to `GhosttySurfaceScreen` through the
    /// `GhosttyTerminalScreenModeling` boundary.
    let terminalScreenAdapter = TmuxTerminalScreenAdapter()

    @Published var session: TmuxTerminalSession?
    @Published var startupFailure: String?

    /// The viewport the root carries into the replacement model on
    /// reconnect for a sized attach. Prefers the last size reported
    /// with the viewport in its settled shape, so disconnecting while
    /// the keyboard is up does not make the next attach first-paint
    /// at the keyboard-shrunken size.
    var carriedClientSize: TmuxSessionController.ClientSize? {
        lastStableClientSize ?? lastSubmittedClientSize
    }

    /// True when no connection exists or is in progress, so the root
    /// model may replace this model (e.g. after a server edit) without
    /// dropping a session the user is still attached to.
    var isDisconnected: Bool {
        guard let session else { return true }
        switch session.state {
        case .detached, .closed: return true
        case .attaching, .syncing, .ready: return false
        }
    }

    let onRuntimeStateChange: (TerminalRuntimeStateUpdate) -> Void
    var runtime: GhosttyKitRuntime?
    var currentTerminalSettings: TerminalSettings
    var reportTracker = TerminalRuntimeStateReportTracker()
    var pendingForegroundInactiveReason: TerminalDisconnectReason?
    var stateObservation: AnyCancellable?
    var transportFailureObservation: AnyCancellable?
    var presentationObservation: AnyCancellable?
    var stopped = false
    /// Reads this server's `@voicemux-*` options while the session is attached.
    var configMonitor: TmuxConfigMonitor?
    /// Reads the server's prefix keys and prefix table at each attach, for the terminal's input.
    var keyTableReader: TmuxKeyTableReader?
    /// Follows each pane's app by subscription, for the toolbar's profile.
    let paneAppMonitor = TmuxPaneAppMonitor(run: { _ in "" })
    let shellHistoryMonitor = TmuxShellHistoryMonitor(run: { _ in "" })
    /// Follows each pane's agent state by subscription, for the menu's dots and the Dynamic Island.
    let agentStateMonitor = TmuxAgentStateMonitor(run: { _ in "" })
    /// Follows whether each pane's program has exited, so a dead pane's screen is read again (`remain-on-exit`).
    let paneDeadMonitor = TmuxPaneDeadMonitor(run: { _ in "" })
    let clientAnnouncer = TmuxClientAnnouncer(build: .current, run: { _ in "" })
    /// The client debug stream, in test builds with a server that shares debug info (`configureDebugStream`).
    var debugChannel: TmuxDebugChannel?
    /// Whether a shown pane is on its alternate screen, which with the tall screen gives tmux the rows above the
    /// toolbar instead of the tall ones.
    let alternateScreenMonitor = TmuxAlternateScreenMonitor(run: { _ in "" })
    var alternateScreenObservation: AnyCancellable?
    /// The top chrome's changes, which move where tmux's first row sits and so the alternate screen's rows.
    var topChromeObservation: AnyCancellable?
    /// How far the keyboard covers this session's terminal while its screen is in front (`noteBottomCover`).
    var bottomCover: CGFloat = 0
    /// Cancels the wait for the keyboard to settle after a turn (`holdsAlternateRowsThroughTurn`); nil with none.
    var turnCoverSettle: (() -> Void)?
    /// The cover the keyboard last came to rest on at each viewport width (`noteSettledCover`).
    var settledCovers: [CGFloat: CGFloat] = [:]
    /// Whether a size held through the turn claimed the active viewport, as the screen on show does with each.
    var turnCoverClaims = false
    /// The active pane's flag the client size was last worked out for (`noteActivePaneAlternateScreen`).
    var isActivePaneOnAlternateScreen = false
    /// A pane's `@voicemux-hist` changed (empty when its shell has no hook), or Enter went to it: the session's
    /// shell history reads it again.
    var onShellHistoryBump: ((TmuxPaneID, String) -> Void)?
    var onEnterSent: ((TmuxPaneID) -> Void)?
    /// tmux said a session on the server was made or killed, by anyone.
    var onSessionsChanged: (() -> Void)?
    /// tmux renamed the session on screen, from another client or this one: its new name.
    var onSessionRenamed: ((String) -> Void)?
    /// The focused pane's app changed, when tmux reports the panes' apps (a server whose config names a profile):
    /// the shell history asks again whether it runs a shell.
    var onShellHistoryPaneAppChange: ((TmuxPaneID) -> Void)?
    /// The session's panes, as each topology lists them: the shell history drops what it kept for any other.
    var onShellHistoryPanes: ((Set<TmuxPaneID>) -> Void)? {
        didSet { if let panes = session?.topology?.panes { onShellHistoryPanes?(Set(panes.map(\.id))) } }
    }
    /// The tmux server the session attached to: the shell history drops all it kept when it's another one.
    var onShellHistoryServer: ((TmuxServerIdentity) -> Void)? {
        didSet { if let server = session?.serverIdentity { onShellHistoryServer?(server) } }
    }
    /// Whether this server can run the prompt hook (tmux 3.2 or later), once tmux has said.
    var onShellHistoryHookSupport: ((Bool) -> Void)?
    var shellHistoryTopologyObservation: AnyCancellable?
    var shellHistoryServerObservation: AnyCancellable?
    /// The name the first topology gives the session (`attached(underName:)`).
    var attachedNameObservation: AnyCancellable?
    let subscriptionRouter = TmuxSubscriptionRouter()
    var appLifecyclePhase: GhosttyAppLifecyclePhase = .active
    /// Called when the focused pane's app changes, by a focus move or the pane's own command, so the toolbar redraws.
    var onFocusedPaneAppChange: (@MainActor () -> Void)?
    var focusedAppObservation: AnyCancellable?
    var lastFocusedPaneApp: String?
    /// The server's "Use this server's tmux config" switch; off, the config monitor doesn't run.
    var usesTmuxConfig = true
    /// Whether the server's tmux config keeps a list for an app other than `default`.
    var configUsesPaneProfiles = false
    /// Receives the `@voicemux-*` options each time the monitor reads them.
    var onTmuxOptions: (@MainActor ([String: String]) -> Void)?
    /// Each tmux config read's outcome, as `TmuxConfigMonitor.onReadResult` reports it.
    var onTmuxConfigReadResult: (@MainActor (Result<Void, any Error>) -> Void)?
    /// Whether the session has moved past its initial `.detached(nil)`; until then it has not been connected.
    var hasLeftInitialState = false
    var initialViewport: TmuxControlViewport?
    var lastSubmittedClientSize: TmuxSessionController.ClientSize?
    var lastStableClientSize: TmuxSessionController.ClientSize?
    var viewportIsStable = true
    var lastViewportPointSize: CGSize?
    var lastViewportScale: CGFloat?
    /// Whether tmux's screen is taller than the one shown: `TmuxClientSizePolicy.tallScreenEnabled`, the single
    /// source the panes' scroll containers read too; only tests set this copy.
    var tallScreenEnabled = TmuxClientSizePolicy.tallScreenEnabled
    /// Whether the shown window shows more than one pane (split, unzoomed), which keeps the screen's own rows; nil
    /// until the first topology says. Unknown counts as split, so the attach (sent before tmux's topology comes) is
    /// never tall for a split window; a single-pane or zoomed one then gets the tall rows once. A reconnect goes by
    /// the old session's split instead (`carriedWindowIsSplit`).
    var shownWindowIsSplit: Bool?
    /// Whether the window was split for the size a reconnect carried (`carriedClientSize`), from the old session's
    /// policy; the root sets it on the replacement model before its first measurement. Until the topology says, the
    /// new session goes by it rather than going to the rows shown and back. A window split while the phone was away
    /// gets the carried tall size at the connect, then the rows shown once.
    var carriedWindowIsSplit: Bool?
    /// Told whenever tmux's topology says the shown window is split or not, for the next attach to start from.
    var onShownWindowSplit: ((Bool) -> Void)?
    /// The size policy of the last measurement: the rows shown and the factor, and so the size sent.
    var clientSizePolicy: TmuxClientSizePolicy?
    /// The columns of the last measured screen, before the terminal width widens them; nil until measured.
    var screenColumns: Int?

    private let initialClientSize: TmuxSessionController.ClientSize?
    let clientSizeScheduler: TmuxClientSizeDebouncer.Scheduler
    lazy var clientSizeDebouncer = TmuxClientSizeDebouncer(scheduler: clientSizeScheduler) { [weak self] size, claim in
        self?.sendClientSize(size, claimActiveViewport: claim)
    }
    /// Called each time a client size actually goes to tmux, after the debounce.
    var onClientSizeSent: ((TmuxSessionController.ClientSize) -> Void)?

    /// A pinch to resize text shows a font size the settings don't have yet: the viewport is measured at it, so the
    /// panes draw at it, but no client size goes to tmux until the size is saved or the preview ends.
    var isPreviewingTerminalFontSize = false
    /// Whether `keepScreenForReconnect` kept this runtime's surfaces and they are not released yet.
    var isKeepingScreen = false

    init(
        target: SessionTarget,
        sessionInstanceID: UUID,
        transportFactory: @escaping TransportFactory,
        onRuntimeStateChange: @escaping (TerminalRuntimeStateUpdate) -> Void,
        initialClientSize: TmuxSessionController.ClientSize? = nil,
        kittyImageSource: TmuxSessionController? = nil,
        clientSizeScheduler: TmuxClientSizeDebouncer.Scheduler = .main
    ) {
        self.clientSizeScheduler = clientSizeScheduler
        self.target = target
        self.sessionInstanceID = sessionInstanceID
        self.onRuntimeStateChange = onRuntimeStateChange
        self.currentTerminalSettings = target.terminalSettings
        self.initialClientSize = initialClientSize
        let flow = "session.open.\(target.workspace.id.uuidString)"
        let runtimeInitStart = GhosttyRuntimeTrace.nowNanos()
        let runtime: GhosttyKitRuntime
        do {
            runtime = try GhosttyKitRuntime(terminalSettings: target.terminalSettings.drawnInTerminal)
        } catch {
            startupFailure = String(describing: error)
            report(.disconnected(Self.runtimeStartFailureReason))
            return
        }
        self.runtime = runtime
        GhosttyRuntimeTrace.flowEventIfActive(
            flow,
            event: "model.runtime.init",
            fields: ["elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: runtimeInitStart)]
        )

        let session = makeSession(
            runtime: runtime, transport: transportFactory(target), kittyImageSource: kittyImageSource
        )
        self.session = session
        // The focused pane holds its frame over the reprint from the send, not from tmux's layout change after it.
        onClientSizeSent = { [weak session] size in session?.noteClientSizeSent(size) }
        activateScreenAdapter(session)

        if let size = initialClientSize {
            initialViewport = TmuxControlViewport(clientSize: size)
        }

        wirePaneMonitors(session)
        wireAlternateScreen(session)
        wireShellHistory(session)
        observeSession(session)

        GhosttyRuntimeTrace.flowEventIfActive(flow, event: "model.session.created")
        if let initialViewport {
            connect(viewport: initialViewport)
        }
    }

    /// The program in the foreground of `paneID`: its shell while it's at the prompt. The pane's app, as the
    /// titles query last read it, when that names a shell; else tmux is asked, since a server's
    /// `@voicemux-app-format` can make the app something other than the program.
    func paneCurrentCommand(_ paneID: TmuxPaneID) async throws -> String {
        if let app = terminalScreenAdapter.paneApps[paneID], ShellHistoryShell(paneCurrentCommand: app) != nil {
            return app
        }
        guard let controller = session?.controller else {
            throw TmuxSessionController.PaneCurrentDirectoryError.paneUnavailable
        }
        return try await controller.paneCurrentCommand(for: paneID)
    }

    /// The current directory of the pane `surfaceID` shows, which tmux is asked for when a preview loads.
    func paneCurrentDirectory(from surfaceID: UUID) -> @Sendable () async throws -> String {
        guard let controller = session?.controller,
              let paneID = terminalScreenAdapter.tmuxPaneID(for: surfaceID)
        else {
            return { throw TmuxSessionController.PaneCurrentDirectoryError.paneUnavailable }
        }
        return { try await controller.paneCurrentDirectory(for: paneID) }
    }
}
