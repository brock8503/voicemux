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

    @Published private(set) var session: TmuxTerminalSession?
    @Published private(set) var startupFailure: String?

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

    private let onRuntimeStateChange: (TerminalRuntimeStateUpdate) -> Void
    private var runtime: GhosttyKitRuntime?
    private var currentTerminalSettings: TerminalSettings
    private var reportTracker = TerminalRuntimeStateReportTracker()
    private var pendingForegroundInactiveReason: TerminalDisconnectReason?
    private var stateObservation: AnyCancellable?
    private var transportFailureObservation: AnyCancellable?
    private var presentationObservation: AnyCancellable?
    private var stopped = false
    /// Reads this server's `@voicemux-*` options while the session is attached.
    private var configMonitor: TmuxConfigMonitor?
    /// Reads the server's prefix keys and prefix table at each attach, for the terminal's input.
    private var keyTableReader: TmuxKeyTableReader?
    /// Follows each pane's app by subscription, for the toolbar's profile.
    let paneAppMonitor = TmuxPaneAppMonitor(run: { _ in "" })
    let shellHistoryMonitor = TmuxShellHistoryMonitor(run: { _ in "" })
    let clientAnnouncer = TmuxClientAnnouncer(build: .current, run: { _ in "" })
    /// Whether a shown pane is on its alternate screen, which with the tall screen gives tmux the rows above the
    /// toolbar instead of the tall ones.
    let alternateScreenMonitor = TmuxAlternateScreenMonitor(run: { _ in "" })
    private var alternateScreenObservation: AnyCancellable?
    /// The top chrome's changes, which move where tmux's first row sits and so the alternate screen's rows.
    private var topChromeObservation: AnyCancellable?
    /// How far the keyboard covers this session's terminal while its screen is in front (`noteBottomCover`).
    private var bottomCover: CGFloat = 0
    /// The active pane's flag the client size was last worked out for (`noteActivePaneAlternateScreen`).
    private var isActivePaneOnAlternateScreen = false
    /// A pane's `@voicemux-hist` changed (empty when its shell has no hook), or Enter went to it: the session's
    /// shell history reads it again.
    var onShellHistoryBump: ((TmuxPaneID, String) -> Void)?
    var onEnterSent: ((TmuxPaneID) -> Void)?
    /// tmux said a session on the server was made or killed, by anyone.
    var onSessionsChanged: (() -> Void)?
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
    private var shellHistoryTopologyObservation: AnyCancellable?
    private var shellHistoryServerObservation: AnyCancellable?
    private let subscriptionRouter = TmuxSubscriptionRouter()
    private var appLifecyclePhase: GhosttyAppLifecyclePhase = .active
    /// Called when the focused pane's app changes, by a focus move or the pane's own command, so the toolbar redraws.
    var onFocusedPaneAppChange: (@MainActor () -> Void)?
    private var focusedAppObservation: AnyCancellable?
    private var lastFocusedPaneApp: String?
    /// The server's "Use this server's tmux config" switch; off, the config monitor doesn't run.
    private var usesTmuxConfig = true
    /// Whether the server's tmux config keeps a list for an app other than `default`.
    private var configUsesPaneProfiles = false
    /// Receives the `@voicemux-*` options each time the monitor reads them.
    var onTmuxOptions: (@MainActor ([String: String]) -> Void)?
    /// Whether the session has moved past its initial `.detached(nil)`; until then it has not been connected.
    private var hasLeftInitialState = false
    private var initialViewport: TmuxControlViewport?
    private var lastSubmittedClientSize: TmuxSessionController.ClientSize?
    private var lastStableClientSize: TmuxSessionController.ClientSize?
    private var viewportIsStable = true
    private var lastViewportPointSize: CGSize?
    private var lastViewportScale: CGFloat?
    /// Whether tmux's screen is taller than the one shown: `TmuxClientSizePolicy.tallScreenEnabled`, the single
    /// source the panes' scroll containers read too; only tests set this copy.
    var tallScreenEnabled = TmuxClientSizePolicy.tallScreenEnabled
    /// Whether the shown window shows more than one pane (split, unzoomed), which keeps the screen's own rows; nil
    /// until the first topology says. Unknown counts as split, so the attach (sent before tmux's topology comes) is
    /// never tall for a split window; a single-pane or zoomed one then gets the tall rows once. A reconnect goes by
    /// the old session's split instead (`carriedWindowIsSplit`).
    private(set) var shownWindowIsSplit: Bool?
    /// Whether the window was split for the size a reconnect carried (`carriedClientSize`), from the old session's
    /// policy; the root sets it on the replacement model before its first measurement. Until the topology says, the
    /// new session goes by it rather than going to the rows shown and back. A window split while the phone was away
    /// gets the carried tall size at the connect, then the rows shown once.
    var carriedWindowIsSplit: Bool?
    /// Told whenever tmux's topology says the shown window is split or not, for the next attach to start from.
    var onShownWindowSplit: ((Bool) -> Void)?
    /// The size policy of the last measurement: the rows shown and the factor, and so the size sent.
    private(set) var clientSizePolicy: TmuxClientSizePolicy?
    /// The columns of the last measured screen, before the terminal width widens them; nil until measured.
    private(set) var screenColumns: Int?

    private let initialClientSize: TmuxSessionController.ClientSize?
    private let clientSizeScheduler: TmuxClientSizeDebouncer.Scheduler
    private lazy var clientSizeDebouncer = TmuxClientSizeDebouncer(scheduler: clientSizeScheduler) { [weak self] size, claim in
        self?.sendClientSize(size, claimActiveViewport: claim)
    }
    /// Called each time a client size actually goes to tmux, after the debounce.
    var onClientSizeSent: ((TmuxSessionController.ClientSize) -> Void)?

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

        let transport = transportFactory(target)
        let session = TmuxTerminalSession(
            app: runtime.appHandle,
            transport: transport,
            baseSurfaceConfig: { [runtime] in
                runtime.makeTmuxBaseSurfaceConfig()
            },
            paneViewTheme: { [weak self, target] in
                self?.currentTerminalSettings.theme ?? target.terminalSettings.theme
            },
            tmuxPath: target.server.tmuxExecutablePath,
            zoomOwner: TmuxZoomOwner(serverID: target.server.id),
            kittyImageSource: kittyImageSource,
            kittyImageKeeping: TmuxSessionController.KittyImageKeeping(
                cache: .shared, serverID: target.server.id, host: "\(target.server.host):\(target.server.port)"
            )
        )
        self.session = session
        // The focused pane holds its frame over the reprint from the send, not from tmux's layout change after it.
        onClientSizeSent = { [weak session] size in session?.noteClientSizeSent(size) }
        terminalScreenAdapter.activate(
            session: session,
            zoomMultipaneWindowsByDefault: currentTerminalSettings.zoomMultipaneWindowsByDefault,
            predictsTyping: currentTerminalSettings.predictsTyping,
            initialViewportHandler: { [weak self] size, scale, claimActiveViewport in
                self?.prepareInitialViewport(
                    size: size,
                    scale: scale,
                    claimActiveViewport: claimActiveViewport
                )
            },
            viewportStabilityHandler: { [weak self] stable in
                self?.setViewportStability(stable)
            },
            bottomCoverHandler: { [weak self] points in
                self?.noteBottomCover(points)
            }
        )

        if let size = initialClientSize {
            initialViewport = TmuxControlViewport(clientSize: size)
        }

        // Announced before it lands, so the value is read on the next turn.
        focusedAppObservation = terminalScreenAdapter.$paneApps
            .combineLatest(session.$topology)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.announceFocusedPaneAppIfChanged() }
        paneAppMonitor.run = { [weak session] command in
            guard let controller = session?.controller else { throw CancellationError() }
            return try await controller.run(command)
        }
        paneAppMonitor.onChange = { [weak self] in self?.terminalScreenAdapter.refreshPaneTitles() }
        paneAppMonitor.onFocusedApp = { [weak self] paneID, app in
            self?.terminalScreenAdapter.applyPolledApp(app, to: paneID)
        }
        paneAppMonitor.focusedPaneID = { [weak self] in self?.focusedPaneID }
        subscriptionRouter.register(TmuxConfigMonitor.subscriptionName) { [weak self] value in
            self?.configMonitor?.subscriptionChanged(name: TmuxConfigMonitor.subscriptionName, value: value)
        }
        subscriptionRouter.register(TmuxPaneAppMonitor.subscriptionName) { [weak self] value in
            self?.paneAppMonitor.subscriptionChanged(name: TmuxPaneAppMonitor.subscriptionName, value: value)
        }
        shellHistoryMonitor.run = { [weak session] command in
            guard let controller = session?.controller else { throw CancellationError() }
            return try await controller.run(command)
        }
        clientAnnouncer.run = { [weak session] command in
            guard let controller = session?.controller else { throw CancellationError() }
            return try await controller.run(command)
        }
        alternateScreenMonitor.run = { [weak session] command in
            guard let controller = session?.controller else { throw CancellationError() }
            return try await controller.run(command)
        }
        // A full-screen program in the active pane gets the rows above the toolbar, and above the keyboard while it
        // is up, and leaving it the shell's rows, through the settling wait as any new size.
        alternateScreenMonitor.onChange = { [weak self] in self?.noteActivePaneAlternateScreen() }
        // Every full-screen program, the tall screen on or off, is shown from its top with no slide.
        alternateScreenMonitor.onPanesChange = { [weak self] in
            guard let self else { return }
            self.terminalScreenAdapter.setAlternatePanes(self.alternateScreenMonitor.alternatePaneIDs)
            self.noteActivePaneAlternateScreen()
        }
        // A clear on a full-screen program's screen is its repaint, not a reprint to hold the frame over.
        alternateScreenMonitor.onAnswer = { [weak self] flags in
            self?.session?.controller?.seedClearScannerAlternateScreens(flags)
        }
        session.onPanePaused = { [weak self] _ in self?.alternateScreenMonitor.panePaused() }
        alternateScreenObservation = session.$topology
            .receive(on: DispatchQueue.main)
            .sink { [weak self] topology in
                guard let self else { return }
                // The split first, so a size the monitor resubmits for a change of screen has it too; when both
                // change, the second resubmit asks for the same size, and the settling wait sends it once.
                if self.tallScreenEnabled { self.updateShownWindowSplit(topology) }
                self.alternateScreenMonitor.update(topology: topology)
                // Another pane made active in a split can be the one on its alternate screen, or not.
                self.noteActivePaneAlternateScreen()
            }
        // The top chrome moves tmux's first row with no new viewport size: a full-screen program's rows follow it.
        topChromeObservation = NotificationCenter.default.publisher(for: TerminalTopOverscan.didChange)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.alternateScreenMonitor.isActivePaneOnAlternateScreen else { return }
                    self.resubmitClientSize()
                }
            }
        session.onPaneScrollRouteChange = { [weak self] paneID, route in
            self?.alternateScreenMonitor.noteRoute(route, of: paneID)
        }
        shellHistoryMonitor.onBump = { [weak self] pane, value in self?.onShellHistoryBump?(pane, value) }
        shellHistoryMonitor.onHookSupport = { [weak self] supported in self?.onShellHistoryHookSupport?(supported) }
        shellHistoryTopologyObservation = session.$topology
            .compactMap { $0.map { Set($0.panes.map(\.id)) } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] panes in self?.onShellHistoryPanes?(panes) }
        shellHistoryServerObservation = session.$serverIdentity
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] server in self?.onShellHistoryServer?(server) }
        subscriptionRouter.register(TmuxShellHistoryMonitor.subscriptionName) { [weak self] value in
            self?.shellHistoryMonitor.subscriptionChanged(name: TmuxShellHistoryMonitor.subscriptionName, value: value)
        }
        session.onEnterSent = { [weak self] pane in self?.onEnterSent?(pane) }
        session.onSessionsChanged = { [weak self] in self?.onSessionsChanged?() }
        session.onSubscriptionChanged = { [weak self] name, value in
            self?.subscriptionRouter.route(name: name, value: value)
        }

        stateObservation = session.$state
            .removeDuplicates()
            .sink { [weak self] state in
                self?.handleSessionState(state)
            }

        // Use the screen's selected pane (including pending pane selection).
        // Observe after Published's willSet so domain and UI read the same
        // current topology, attachment, renderer availability, and frame.
        presentationObservation = terminalScreenAdapter.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak session] in
                guard let self, !self.stopped, session?.state == .ready else { return }
                self.report(TerminalReadinessProjector.runtimeState(
                    self.terminalScreenAdapter.terminalScreenPresentationProjection.readiness
                ), source: .readiness)
            }

        // A failed connect can leave the state unchanged (.detached(nil)
        // before and after), which the deduplicated state stream drops;
        // the failure itself is the report-worthy signal.
        transportFailureObservation = session.$transportFailure
            .compactMap { $0 }
            .sink { [weak self] failure in
                self?.report(.disconnected(failure))
            }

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

    private func connect(viewport: TmuxControlViewport) {
        initialViewport = viewport
        let initialSize = TmuxSessionController.ClientSize(
            cols: UInt32(viewport.columns),
            rows: UInt32(viewport.rows)
        )
        lastSubmittedClientSize = initialSize
        if viewportIsStable { lastStableClientSize = initialSize }
        clientSizeDebouncer.seed(initialSize)
        report(currentRuntimeState(for: session?.state ?? .attaching, connecting: true))
        session?.connect(viewport: viewport)
    }

    private func prepareInitialViewport(
        size: CGSize,
        scale: CGFloat,
        claimActiveViewport: Bool = false
    ) {
        guard !stopped else { return }
        guard let runtime else { return }
        lastViewportPointSize = size
        lastViewportScale = scale

        do {
            guard let measurement = try runtime.measureTmuxViewportLayout(
                size: size,
                scale: scale
            ) else {
                return
            }
            let isFirstMeasurement = session?.viewportMeasurement == nil
            session?.updateViewportMeasurement(measurement)
            guard !isPreviewingTerminalFontSize || initialViewport == nil else { return }
            let policy = clientSizePolicy(for: measurement, viewportHeight: size.height)
            if initialViewport == nil {
                guard !isFirstMeasurement else { return connectAfterLayout() }
                connect(viewport: Self.viewport(measurement.controlViewport, size: policy.clientSize))
            } else {
                _ = submitClientSizeIfChanged(policy.clientSize, claimActiveViewport: claimActiveViewport)
            }
        } catch {
            startupFailure = String(describing: error)
            report(.disconnected(Self.initialViewportFailureReason))
        }
    }

    /// The screen lays its terminal out a row of the measured cell height below its top bar, so a first measurement,
    /// taken before it had one, is rows taller than the terminal laid out next: attached at it, the attach sent tmux a
    /// second size just after ready, which paused and recaptured every pane. The connect waits for the next size, or
    /// goes at the last one should none come.
    private func connectAfterLayout() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.initialViewport == nil, let size = self.lastViewportPointSize,
                  let scale = self.lastViewportScale else { return }
            self.prepareInitialViewport(size: size, scale: scale)
        }
    }

    /// The size policy for the `measurement` of a terminal `viewportHeight` points tall: its columns, and its rows
    /// (the rows the screen shows, without its chrome) made taller by the tall screen's factor; on the alternate
    /// screen, the rows that end above the toolbar's keys (`TmuxClientSizePolicy.altRows`).
    private func clientSizePolicy(
        for measurement: GhosttyTerminalViewportMeasurement,
        viewportHeight: CGFloat
    ) -> TmuxClientSizePolicy {
        let viewport = measurement.controlViewport
        screenColumns = Int(viewport.columns)
        let cellHeight = measurement.cellMetrics.pointHeight
        let altRows = TmuxClientSizePolicy.altRows(
            viewportHeight: Double(viewportHeight),
            cellHeight: Double(cellHeight),
            gridShift: Double(TerminalTopOverscan.gridShift(
                cellHeight: cellHeight, scale: CGFloat(measurement.cellMetrics.contentScale)
            )),
            toolbarTopPadding: Double(GhosttyTerminalCoverModel.toolbarTopPadding),
            visibleRows: UInt32(viewport.rows)
        )
        // With the keyboard up, the rows above it (`noteBottomCover`); only a full-screen program takes them.
        let bottomCover = Double(self.bottomCover)
        let altRowsAboveKeyboard = bottomCover > 0
            ? TmuxClientSizePolicy.altRows(
                viewportHeight: Double(viewportHeight) - bottomCover,
                cellHeight: Double(cellHeight),
                gridShift: Double(TerminalTopOverscan.gridShift(
                    cellHeight: cellHeight, scale: CGFloat(measurement.cellMetrics.contentScale)
                )),
                toolbarTopPadding: Double(GhosttyTerminalCoverModel.toolbarTopPadding),
                visibleRows: UInt32(viewport.rows)
            )
            : altRows
        let policy = TmuxClientSizePolicy(
            visibleRows: UInt32(viewport.rows),
            columns: UInt32(viewport.columns),
            factor: TmuxClientSizePolicy.effectiveFactor(
                setting: currentTerminalSettings.effectiveTallScreenFactor,
                enabled: tallScreenEnabled
            ),
            altRows: altRowsAboveKeyboard,
            focusedPaneOnAlternateScreen: alternateScreenMonitor.isActivePaneOnAlternateScreen,
            isSplit: shownWindowIsSplit ?? carriedWindowIsSplit ?? true,
            isKeyboardCovering: bottomCover > 0,
            widthPercent: currentTerminalSettings.terminalWidthPercent
        )
        if policy != clientSizePolicy {
            clientSizePolicy = policy
            session?.noteClientSizePolicy(policy)
            VoiceMuxLog.info(.tmux, "clientSize.policy", [
                "cols": policy.columns,
                "visible_rows": policy.visibleRows,
                "rows": policy.rows,
                "factor": policy.factor,
                "tall": policy.isTall,
                "alt": policy.focusedPaneOnAlternateScreen ? 1 : 0,
                "alt_rows": policy.altRows ?? 0,
                "split": policy.isSplit ? 1 : 0,
                "keyboard": policy.isKeyboardCovering ? 1 : 0,
                "width_percent": policy.widthPercent,
            ])
        }
        return policy
    }

    /// This session's screen says how far the keyboard covers its terminal (0 with it down, or the screen behind
    /// another): a full-screen program shown here gets the rows above it, through the settling wait as any new size.
    /// The shell's screen never resizes for it.
    func noteBottomCover(_ points: CGFloat) {
        let points = points.isFinite ? max(points, 0) : 0
        guard points != bottomCover else { return }
        bottomCover = points
        guard alternateScreenMonitor.isActivePaneOnAlternateScreen else { return }
        resubmitClientSize()
    }

    /// The shown window's active pane went to or left its alternate screen (`isActivePaneOnAlternateScreen`): its
    /// size goes again. Asked on every change of the panes' flags or the topology; only a change resubmits.
    private func noteActivePaneAlternateScreen() {
        let now = alternateScreenMonitor.isActivePaneOnAlternateScreen
        guard now != isActivePaneOnAlternateScreen else { return }
        isActivePaneOnAlternateScreen = now
        resubmitClientSize()
    }

    /// The shown window in `topology` went to or left a split: its size goes again, through the settling wait.
    /// A topology with no shown window (the publisher's first nil) leaves it unknown.
    private func updateShownWindowSplit(_ topology: TmuxSessionController.TopologySnapshot?) {
        guard let shown = TmuxAlternateScreenMonitor.shownPanes(in: topology) else { return }
        let isSplit = shown.paneIDs.count > 1
        guard isSplit != shownWindowIsSplit else { return }
        shownWindowIsSplit = isSplit
        onShownWindowSplit?(isSplit)
        resubmitClientSize()
    }

    /// The size for the last measured viewport again, as the policy now has it.
    private func resubmitClientSize() {
        guard let lastViewportPointSize, let lastViewportScale else { return }
        prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
    }

    /// The single host authority for this control connection's client grid.
    /// Record before queueing so repeated pane layouts cannot enqueue duplicate
    /// controller work while the first submission is still pending. A changed
    /// size waits for the screen to settle (`TmuxClientSizeDebouncer`); a claim
    /// of the active viewport goes at once.
    @discardableResult
    func submitClientSizeIfChanged(
        _ size: TmuxSessionController.ClientSize,
        claimActiveViewport: Bool = false
    ) -> Bool {
        guard !stopped, let controller = session?.controller else { return false }
        let sizeChanged = size != lastSubmittedClientSize
        guard sizeChanged || claimActiveViewport else { return false }
        if sizeChanged {
            lastSubmittedClientSize = size
            if viewportIsStable { lastStableClientSize = size }
        }
        clientSizeDebouncer.request(size, claimActiveViewport: claimActiveViewport)
        return true
    }

    /// The one place a client size goes to tmux.
    private func sendClientSize(_ size: TmuxSessionController.ClientSize, claimActiveViewport: Bool) {
        guard !stopped, let controller = session?.controller else { return }
        controller.setClientSize(
            cols: size.cols,
            rows: size.rows,
            claimActiveViewport: claimActiveViewport
        )
        onClientSizeSent?(size)
    }

    private func setViewportStability(_ stable: Bool) {
        viewportIsStable = stable
        if stable { lastStableClientSize = lastSubmittedClientSize }
    }

    func setSelected(_ selected: Bool) {
        paneAppMonitor.isSelected = selected
        session?.setSelected(selected)
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        // Presentation discontinuity handling lives in the renderer
        // (visibility-resume full damage); here we gate drawing.
        session?.setAppActive(phase == .active)
        appLifecyclePhase = phase
        paneAppMonitor.isAppActive = phase == .active
        switch phase {
        case .active: configMonitor?.appDidBecomeActive()
        case .background: configMonitor?.appDidEnterBackground()
        case .inactive: break
        }

        guard phase == .active else { return }
        guard let session, case .ready = session.state else {
            reportForegroundDisconnectedStateIfNeeded()
            return
        }

        Task { [weak self] in
            await self?.handleForegroundActivation()
        }
    }

    private func handleForegroundActivation() async {
        guard !stopped else { return }
        if let session,
           case .ready = session.state,
           let reason = await session.invalidateInactiveTransportOnForeground(
               willInvalidate: { reason in
                   pendingForegroundInactiveReason = reason
               }
           ) {
            if pendingForegroundInactiveReason != nil {
                pendingForegroundInactiveReason = nil
                report(.disconnected(reason), source: .foreground)
            }
            return
        }

        reportForegroundDisconnectedStateIfNeeded()
    }

    private func reportForegroundDisconnectedStateIfNeeded() {
        // Foreground is a reconnect opportunity: re-surface a
        // disconnected state with the foreground source so the root's
        // auto-reconnect policy can act on it (the report tracker
        // re-reports foreground disconnects even when unchanged).
        if let state = foregroundDisconnectedState() {
            report(state, source: .foreground)
        }
    }

    private func foregroundDisconnectedState() -> TerminalRuntimeState? {
        guard let session else {
            return .disconnected(Self.runtimeStartFailureReason)
        }

        switch session.state {
        case .attaching, .syncing, .ready:
            return nil
        case .detached(nil) where !hasLeftInitialState && session.transportFailure == nil:
            // Not attached yet (waiting for its viewport, or still connecting): a connection still to come,
            // not a disconnect.
            return nil
        case .detached, .closed:
            return currentRuntimeState(for: session.state, connecting: false)
        }
    }

    /// Live settings application: updates the runtime's canonical app config
    /// before each retained pane surface re-snapshots it in place.
    func applyTerminalSettings(_ settings: TerminalSettings) throws {
        // Saved settings end a pinch's preview: their size is the one tmux gets.
        isPreviewingTerminalFontSize = false
        guard settings != currentTerminalSettings else { return }
        defer { updateWantsApps() }
        terminalScreenAdapter.setZoomMultipaneWindowsByDefault(
            settings.zoomMultipaneWindowsByDefault
        )
        terminalScreenAdapter.setPredictsTyping(settings.predictsTyping)
        let clientSizeChanged = settings.effectiveTallScreenFactor
            != currentTerminalSettings.effectiveTallScreenFactor
            || settings.terminalWidthPercent != currentTerminalSettings.terminalWidthPercent
        guard !settings.hasSameTerminalAppearance(as: currentTerminalSettings) else {
            currentTerminalSettings = settings
            // A new factor or width is a new client size, through the settling wait as any other.
            if clientSizeChanged, let lastViewportPointSize, let lastViewportScale {
                prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
            }
            return
        }
        try runtime?.applyTerminalSettings(settings.drawnInTerminal)
        currentTerminalSettings = settings
        session?.applyTerminalConfiguration(theme: settings.theme)
        if let lastViewportPointSize, let lastViewportScale {
            prepareInitialViewport(size: lastViewportPointSize, scale: lastViewportScale)
        }
    }

    /// The font size the terminal draws at now (`TerminalSettings.terminalFontSize`, or the device's default size),
    /// where a pinch to resize text starts.
    var drawnTerminalFontSize: Float32? {
        GhosttyTerminalAppearancePolicy.currentDeviceFontSize(settings: currentTerminalSettings.drawnInTerminal)
    }

    /// Draws the terminal at `fontSize` while a pinch to resize text goes on, and nil at the current settings again.
    /// The runtime takes the font, each pane's surface takes it from the runtime (the app's config alone leaves a
    /// surface drawing its old font in a larger frame), and the viewport is measured again at it, so the panes lay
    /// out and draw at each size as the pinch reaches it; tmux gets no new client size until the pinch's size is
    /// saved (`applyTerminalSettings`), so the pinch resizes the window once, at its end.
    func previewTerminalFontSize(_ fontSize: Float32?) throws {
        guard let runtime else { return }
        var drawn = currentTerminalSettings.drawnInTerminal
        if let fontSize { drawn.fontSize = fontSize }
        try runtime.applyTerminalSettings(drawn)
        session?.applyTerminalConfiguration(theme: currentTerminalSettings.theme)
        isPreviewingTerminalFontSize = fontSize != nil
        resubmitClientSize()
    }

    /// A pinch to resize text shows a font size the settings don't have yet: the viewport is measured at it, so the
    /// panes draw at it, but no client size goes to tmux until the size is saved or the preview ends.
    private var isPreviewingTerminalFontSize = false

    private func stopAlternateScreenMonitor() {
        alternateScreenObservation = nil
        topChromeObservation = nil
        bottomCover = 0
        session?.onPaneScrollRouteChange = nil
        alternateScreenMonitor.stop()
    }

    func stop(_ reason: TerminalRuntimeStopReason = .sessionEnded) async {
        guard !stopped else { return }
        stopped = true
        clientSizeDebouncer.stop()
        stopAlternateScreenMonitor()
        stateObservation = nil
        transportFailureObservation = nil
        presentationObservation = nil
        stopConfigMonitor()
        // Ended here, so this client's entry goes; one a dropped link leaves behind, the plugin's reader prunes.
        if reason == .sessionEnded { await clientAnnouncer.leave() }
        await tearDown(reason)
    }

    /// Ends this runtime's connection but keeps its pane surfaces and scrollback, so a reconnect can go on showing
    /// the terminal (and let it scroll) until the replacement draws. Nil when there is nothing on screen to keep,
    /// and then the runtime is left as it was, to be stopped as usual.
    ///
    /// The runtime stops reporting and sends nothing more; a later `stop` does nothing. Releasing the returned
    /// terminal frees the surfaces and finishes the shutdown.
    func keepScreenForReconnect() -> GhosttyKeptTerminal? {
        guard !stopped, let session else { return nil }
        let viewport = terminalScreenAdapter.terminalScreenPresentationProjection.viewport
        let surfaceLookup = terminalScreenAdapter.terminalManagedSurfaceLookup
        guard viewport.panes.contains(where: {
            $0.visibleFrame != nil && surfaceLookup.managedSurface(for: $0.id) != nil
        }) else { return nil }
        stopped = true
        clientSizeDebouncer.stop()
        stopAlternateScreenMonitor()
        stateObservation = nil
        transportFailureObservation = nil
        presentationObservation = nil
        stopConfigMonitor()
        isKeepingScreen = true
        // The panes keep drawing after the link closes, so scrolling the kept screen shows.
        session.keepPresentingForKeptScreen()
        // As a dropped connection does: the link closes, the panes and their history stay.
        Task { await session.disconnect() }
        return GhosttyKeptTerminal(
            surfaceLookup: surfaceLookup,
            viewport: viewport,
            onAppActiveChange: { [weak session] in session?.setAppActive($0) },
            scrollPositions: { [weak adapter = terminalScreenAdapter] in
                (adapter?.scrollPositionsByPane() ?? [:]).reduce(into: [:]) { $0[AnyHashable($1.key)] = $1.value }
            }
        ) {
            // The closure holds the model, and with it the surfaces, until the terminal is released.
            Task { await self.releaseKeptScreen() }
        }
    }

    /// Opens this terminal's panes where a kept terminal of the same session had them scrolled.
    /// True while some pane's rows are still to come; `whenSettled` says when they have come, or stopped coming.
    @discardableResult
    func restoreScrollPositions(
        _ positions: [AnyHashable: GhosttyKeptScrollAnchor],
        whenSettled: @escaping (GhosttyManagedSurface.AnchorSettlement) -> Void = { _ in }
    ) -> Bool {
        terminalScreenAdapter.restoreScrollPositions(
            positions.reduce(into: [:]) { result, entry in
                if let paneID = entry.key.base as? TmuxPaneID { result[paneID] = entry.value }
            },
            whenSettled: whenSettled
        )
    }

    /// Calls `fitted` once the window on screen is at this client's width and drawn there, and returns why it
    /// isn't yet; nil, calling nothing, when it is now or there is no session.
    func whenFitted(_ fitted: @escaping () -> Void) -> TmuxScreenFit? {
        session?.whenFitted(fitted)
    }

    /// Whether `keepScreenForReconnect` kept this runtime's surfaces and they are not released yet.
    private(set) var isKeepingScreen = false

    private func releaseKeptScreen() async {
        guard isKeepingScreen else { return }
        isKeepingScreen = false
        await tearDown(.replacedByNewAttempt)
    }

    private func tearDown(_ reason: TerminalRuntimeStopReason) async {
        stopConfigMonitor()
        if reason == .sessionEnded {
            terminalScreenAdapter.releaseZoomOwnership()
        }
        terminalScreenAdapter.invalidate()
        if let session {
            await session.shutdown()
        }
        session = nil
        runtime = nil
    }

    // MARK: Domain state reporting

    private func handleSessionState(_ state: TmuxSessionController.SessionState) {
        if state != .detached(nil) { hasLeftInitialState = true }
        if case .ready = state {
            pendingForegroundInactiveReason = nil
            startConfigMonitor()
            startKeyTableReader()
        } else {
            stopConfigMonitor()
            stopKeyTableReader()
        }
        paneAppMonitor.isAttached = state == .ready
        shellHistoryMonitor.isAttached = state == .ready
        clientAnnouncer.isAttached = state == .ready
        if case .detached = state,
           let reason = pendingForegroundInactiveReason {
            pendingForegroundInactiveReason = nil
            report(.disconnected(reason), source: .foreground)
            return
        }
        report(currentRuntimeState(for: state, connecting: false))
    }

    /// The app in the pane that has focus in the shown window (lowercased, as tmux reports it), nil until known.
    var focusedPaneApp: String? {
        focusedPaneID.flatMap { terminalScreenAdapter.paneApps[$0] }
    }

    /// The pane the session's active window is on.
    var focusedPaneID: TmuxPaneID? {
        guard let topology = session?.topology,
              let windowID = topology.activeWindowID
        else { return nil }
        return topology.windows.first(where: { $0.id == windowID })?.activePaneID
    }

    private func announceFocusedPaneAppIfChanged() {
        let app = focusedPaneApp
        guard app != lastFocusedPaneApp else { return }
        lastFocusedPaneApp = app
        onFocusedPaneAppChange?()
        if app != nil, let pane = focusedPaneID { onShellHistoryPaneAppChange?(pane) }
    }

    /// Follows the server's config for the panes' apps: the format they are asked in, and whether any profile
    /// makes them matter. Without one, here or in this device's additions, nothing subscribes or polls.
    func applyPaneAppConfig(_ config: TmuxVoiceMuxConfig?) {
        paneAppMonitor.appFormat = config?.appFormat
        configUsesPaneProfiles = config?.usesPaneProfiles ?? false
        updateWantsApps()
        guard terminalScreenAdapter.appFormat != config?.appFormat else { return }
        terminalScreenAdapter.appFormat = config?.appFormat
        terminalScreenAdapter.refreshPaneTitles()
    }

    /// The panes' apps matter when the server's config or this device's additions name an app.
    private func updateWantsApps() {
        paneAppMonitor.wantsApps = configUsesPaneProfiles || currentTerminalSettings.addsForPaneProfiles
    }

    /// Follows the server's "Use this server's tmux config" switch. Off, the server's options are neither
    /// read nor watched; on again, they are read at once.
    func setUsesTmuxConfig(_ isOn: Bool) {
        guard usesTmuxConfig != isOn else { return }
        usesTmuxConfig = isOn
        if isOn {
            if case .ready = session?.state {
                startConfigMonitor()
                startKeyTableReader()
            }
        } else {
            configMonitor?.turnOff()
            configMonitor = nil
            stopKeyTableReader()
        }
    }

    private func startConfigMonitor() {
        guard configMonitor == nil, usesTmuxConfig, !stopped, let controller = session?.controller else { return }
        let monitor = TmuxConfigMonitor(run: { try await controller.run($0) })
        monitor.onOptions = { [weak self] options in self?.onTmuxOptions?(options) }
        configMonitor = monitor
        if appLifecyclePhase == .background { monitor.appDidEnterBackground() }
        monitor.start()
    }

    /// One read per attach: tmux tells a control client nothing when a binding changes. The bindings are part of
    /// the server's tmux config, so a server whose config the user opted out of is never asked for them.
    private func startKeyTableReader() {
        guard keyTableReader == nil, usesTmuxConfig, !stopped, let controller = session?.controller else { return }
        let reader = TmuxKeyTableReader(run: { try await controller.run($0) })
        reader.onTable = { [weak self] table in self?.terminalScreenAdapter.tmuxKeyTable = table }
        keyTableReader = reader
        reader.start()
    }

    /// Opting out also forgets the bindings read, so the terminal holds only Ctrl+B again, for Ctrl+B [.
    private func stopKeyTableReader() {
        keyTableReader?.stop()
        keyTableReader = nil
        if !usesTmuxConfig { terminalScreenAdapter.tmuxKeyTable = nil }
    }

    private func stopConfigMonitor() {
        paneAppMonitor.isAttached = false
        shellHistoryMonitor.isAttached = false
        configMonitor?.stop()
        configMonitor = nil
    }

    private func currentRuntimeState(
        for state: TmuxSessionController.SessionState,
        connecting: Bool
    ) -> TerminalRuntimeState {
        switch state {
        case .attaching, .syncing:
            return .connecting
        case .ready:
            return TerminalReadinessProjector.runtimeState(
                terminalScreenAdapter.terminalScreenPresentationProjection.readiness
            )
        case .detached(let reason):
            if connecting {
                // A connection is being initiated from the session's
                // initial detached state: report progress, not the stale
                // detach.
                return .connecting
            }
            if let reason {
                return .disconnected(reason.terminalDisconnectReason)
            }
            return .disconnected(
                session?.transportFailure ?? TerminalDisconnectReason(
                    kind: .unknown,
                    message: "disconnected"
                )
            )
        case .closed(let reason):
            return .disconnected(reason.terminalDisconnectReason)
        }
    }

    private func report(
        _ state: TerminalRuntimeState,
        source: TerminalRuntimeStateUpdateSource = .runtime
    ) {
        guard reportTracker.shouldReport(state: state, source: source) else {
            return
        }
        onRuntimeStateChange(TerminalRuntimeStateUpdate(
            workspaceID: target.workspace.id,
            instanceID: sessionInstanceID,
            state: state,
            source: source
        ))
    }

    private static let runtimeStartFailureReason = TerminalDisconnectReason(
        kind: .runtime,
        message: "terminal runtime failed to initialize"
    )

    private static let initialViewportFailureReason = TerminalDisconnectReason(
        kind: .runtime,
        message: "terminal viewport failed to initialize"
    )
}
