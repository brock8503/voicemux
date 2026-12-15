import Foundation

/// The screen model behind one active session. The root speaks to it
/// through these operations; the view builds the shared screen over the model's adapter.
@MainActor
enum TerminalRuntime {
    case tmux(TmuxScreenModel)

    var target: SessionTarget {
        switch self {
        case .tmux(let model): model.target
        }
    }

    /// True when no connection is open or opening, so the root may replace the model.
    var isDisconnected: Bool {
        switch self {
        case .tmux(let model): model.isDisconnected
        }
    }

    /// Where a preview's file is on the server: an absolute path as printed, a relative one in the current
    /// directory of the pane it was printed in, which tmux reports when asked.
    func terminalPreviewPathResolver(
        for candidate: TerminalPreviewCandidate,
        from surfaceID: UUID
    ) -> TerminalPreviewSession.PathResolver {
        switch candidate.target {
        case .localhost, .web:
            // Live targets and web addresses carry their destination; the session never invokes this resolver
            // for them.
            return { "" }
        case .file(.absolute(let remotePath)):
            return { remotePath }
        case .file(.home):
            // The preview session resolves a `~/` path against the server's home; it never invokes this.
            return { "" }
        case .file(.relative(let path)):
            let relativePath = TerminalPreviewPath.relative(path)
            let currentDirectory = switch self {
            case .tmux(let model): model.paneCurrentDirectory(from: surfaceID)
            }
            return { try relativePath.resolved(relativeTo: try await currentDirectory()) }
        }
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        switch self {
        case .tmux(let model): model.handleAppLifecyclePhase(phase)
        }
    }

    func applyTerminalSettings(_ settings: TerminalSettings) throws {
        switch self {
        case .tmux(let model): try model.applyTerminalSettings(settings)
        }
    }

    /// The font size the terminal draws at now, where a pinch to resize text starts.
    var drawnTerminalFontSize: Float32? {
        switch self {
        case .tmux(let model): model.drawnTerminalFontSize
        }
    }

    /// Draws the terminal at a pinch's font size while it goes on (nil: at its settings again), with no resize.
    func previewTerminalFontSize(_ fontSize: Float32?) throws {
        switch self {
        case .tmux(let model): try model.previewTerminalFontSize(fontSize)
        }
    }

    /// Follows the server's tmux config switch: off, its `@voicemux-*` options are neither read nor watched; on,
    /// they are read at once if the session is attached.
    func setUsesTmuxConfig(_ isOn: Bool) {
        switch self {
        case .tmux(let model): model.setUsesTmuxConfig(isOn)
        }
    }

    func readTmuxConfigAgain() {
        switch self {
        case .tmux(let model): model.readTmuxConfigAgain()
        }
    }

    /// Follows the server's config for the session's panes' apps (`@voicemux-app-format` and its profiles).
    func applyPaneAppConfig(_ config: TmuxVoiceMuxConfig?) {
        switch self {
        case .tmux(let model): model.applyPaneAppConfig(config)
        }
    }

    /// Whether the root shows this session; only a shown session draws. A tmux session stays attached
    /// either way, and its screen claims the viewport once selected.
    func setSelected(_ selected: Bool) {
        switch self {
        case .tmux(let model): model.setSelected(selected)
        }
    }

    func stop(_ reason: TerminalRuntimeStopReason) async {
        switch self {
        case .tmux(let model): await model.stop(reason)
        }
    }

    /// Ends the connection but keeps the terminal on screen for a reconnect; nil when there is nothing to keep.
    func keepScreenForReconnect() -> GhosttyKeptTerminal? {
        switch self {
        case .tmux(let model): model.keepScreenForReconnect()
        }
    }

    /// Opens the panes where the kept terminal of the reconnect this runtime replaces had them scrolled. True
    /// while some pane's rows are still to come; `whenSettled` says when they have come, or stopped coming.
    func restoreScrollPositions(
        _ positions: [AnyHashable: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void
    ) -> Bool {
        switch self {
        case .tmux(let model): model.restoreScrollPositions(positions, whenSettled: whenSettled)
        }
    }

    /// Calls `fitted` once the window on screen is at this client's width and drawn there, and returns why it
    /// isn't yet; nil, calling nothing, when it is now.
    func whenFitted(_ fitted: @escaping () -> Void) -> TmuxScreenFit? {
        switch self {
        case .tmux(let model): model.whenFitted(fitted)
        }
    }
}

struct ActiveTerminalScreenEntry: Identifiable {
    let id: SavedWorkspace.ID
    let instanceID: UUID
    let runtimeAttemptKey: TerminalRuntimeAttemptKey
    let presentation: GhosttySurfaceScreenPresentation
    /// The session's effective settings as they are now; the runtime's own target keeps those it was made with.
    let terminalSettings: TerminalSettings
    let runtime: TerminalRuntime
    let reconnectCarryover: GhosttyReconnectCarryover
    let attachmentTransferServiceFactory: @Sendable () -> any GhosttyAttachmentTransferService
    let terminalPreviewClientFactory: @Sendable () -> TerminalPreviewClient?
    let shellHistory: ShellHistorySource?

    init(
        session: ActiveTerminalSession,
        toolbarItems: [InputSurfaceItem],
        composerItems: [InputSurfaceItem],
        tmuxConfig: TmuxSessionConfig?,
        runtime: TerminalRuntime,
        reconnectCarryover: GhosttyReconnectCarryover,
        attachmentTransferServiceFactory: @escaping @Sendable () -> any GhosttyAttachmentTransferService,
        terminalPreviewClientFactory: @escaping @Sendable () -> TerminalPreviewClient?,
        shellHistory: ShellHistorySource? = nil
    ) {
        self.shellHistory = shellHistory
        self.id = session.id
        self.instanceID = session.instanceID
        self.runtimeAttemptKey = TerminalRuntimeAttemptKey(session: session)
        self.presentation = GhosttySurfaceScreenPresentation(
            workspaceID: session.target.workspace.id,
            sessionName: session.target.workspace.sessionName,
            serverName: session.target.server.displayName,
            terminalTheme: session.target.terminalSettings.theme,
            toolbarItems: toolbarItems,
            composerItems: composerItems,
            tmuxConfig: tmuxConfig,
            loadingTitle: TerminalRuntimeStatusPresentation.projection(
                for: session.runtimeState
            ).loadingTitle ?? TerminalRuntimeStatusPresentation.defaultLoadingTitle,
            runtimeState: session.runtimeState,
            terminalWidthFactor: session.target.terminalSettings.terminalWidthFactor,
            pinchResizesText: session.target.terminalSettings.pinchResizesText,
            serverIsOnLocalNetwork: LocalNetworkHost.contains(session.target.server.host)
        )
        self.terminalSettings = session.target.terminalSettings
        self.runtime = runtime
        self.reconnectCarryover = reconnectCarryover
        self.attachmentTransferServiceFactory = attachmentTransferServiceFactory
        self.terminalPreviewClientFactory = terminalPreviewClientFactory
    }
}
