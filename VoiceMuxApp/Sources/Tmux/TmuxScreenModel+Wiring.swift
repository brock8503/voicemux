import Combine
import Foundation
import GhosttyKit

extension TmuxScreenModel {
    /// The session for `runtime` over `transport`, drawing in this model's theme.
    func makeSession(
        runtime: GhosttyKitRuntime, transport: any TmuxControlTransport, kittyImageSource: TmuxSessionController?
    ) -> TmuxTerminalSession {
        TmuxTerminalSession(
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
    }

    /// Presents `session` through the screen adapter, which reports the viewport, its stability and the cover.
    func activateScreenAdapter(_ session: TmuxTerminalSession) {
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
    }

    /// A command runner through `session`'s controller, for the monitors; it throws once the session has none.
    static func controllerRun(_ session: TmuxTerminalSession) -> @MainActor (String) async throws -> String {
        { [weak session] command in
            guard let controller = session?.controller else { throw CancellationError() }
            return try await controller.run(command)
        }
    }

    /// The focused pane's app, and the monitors' command runners and subscriptions.
    func wirePaneMonitors(_ session: TmuxTerminalSession) {
        // Announced before it lands, so the value is read on the next turn.
        focusedAppObservation = terminalScreenAdapter.paneAppsPublisher
            .combineLatest(session.$topology)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.announceFocusedPaneAppIfChanged() }
        paneAppMonitor.run = Self.controllerRun(session)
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
        agentStateMonitor.run = Self.controllerRun(session)
        agentStateMonitor.onChange = { [weak self] paneID, state in
            self?.terminalScreenAdapter.applyAgentState(state, to: paneID)
        }
        subscriptionRouter.register(TmuxAgentStateMonitor.subscriptionName) { [weak self] value in
            self?.agentStateMonitor.subscriptionChanged(name: TmuxAgentStateMonitor.subscriptionName, value: value)
        }
        paneDeadMonitor.run = Self.controllerRun(session)
        paneDeadMonitor.onRecapture = { [weak session] paneID in session?.controller.requestRefreshPane(paneID) }
        subscriptionRouter.register(TmuxPaneDeadMonitor.subscriptionName) { [weak self] value in
            self?.paneDeadMonitor.subscriptionChanged(name: TmuxPaneDeadMonitor.subscriptionName, value: value)
        }
        shellHistoryMonitor.run = Self.controllerRun(session)
        clientAnnouncer.run = Self.controllerRun(session)
        alternateScreenMonitor.run = Self.controllerRun(session)
    }

    /// The alternate screen monitor, from the topology, the top chrome and each pane's scroll route.
    func wireAlternateScreen(_ session: TmuxTerminalSession) {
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
    }

    /// The shell history's bumps, hook support, panes, server and subscription, and the session's own callbacks.
    func wireShellHistory(_ session: TmuxTerminalSession) {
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
        session.onSessionRenamed = { [weak self] name in self?.onSessionRenamed?(name) }
        attachedNameObservation = session.$topology
            .compactMap { $0?.sessionName }
            .first()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] name in self?.attached(underName: name) }
        session.onSubscriptionChanged = { [weak self] name, value in
            self?.subscriptionRouter.route(name: name, value: value)
        }
    }

    /// The session's state, presentation and transport failures, reported as the runtime's state.
    func observeSession(_ session: TmuxTerminalSession) {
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
    }

    /// The session's name as the attach found it. A reattach that found the session by its id, renamed while the
    /// link was down, attaches under the new name: the owner takes it as it takes a rename tmux reports.
    func attached(underName name: String) {
        guard name != target.workspace.sessionName else { return }
        VoiceMuxLog.info(.tmux, "session.attachedUnderNewName", [:])
        onSessionRenamed?(name)
    }
}
