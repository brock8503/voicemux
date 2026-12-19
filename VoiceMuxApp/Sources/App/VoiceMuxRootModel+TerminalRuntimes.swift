import Combine
import Foundation
import SwiftUI

// Terminal runtimes and their prepared transports: making, activating and stopping them.
extension VoiceMuxRootModel {
    /// Back to Home, saying why: the session to reconnect isn't open any more.
    private func reconnectFoundNoSession(_ id: SavedWorkspace.ID, source: TerminalReconnectSource) {
        logger.log(.error, .reconnect, "reconnect.failed", [
            "session": VoiceMuxReconnectLog.sessionTag(id), "source": source.traceLabel,
        ], error: ReconnectError.sessionNotOpen)
        setState(.library)
        VoiceMuxToastQueue.shared.post(.warning, Self.reconnectFoundNoSessionMessage)
    }

    static let reconnectFoundNoSessionMessage = "Couldn’t reconnect: the session was closed"

    func reconnectActiveSession(
        _ id: SavedWorkspace.ID,
        source: TerminalReconnectSource
    ) {
        guard let currentSession = VoiceMuxActiveSessionCollection.session(id, in: activeSessions) else {
            // The session closed under the button (or another screen's), so there is nothing to reconnect.
            return reconnectFoundNoSession(id, source: source)
        }

        GhosttyRuntimeTrace.flowBegin(
            sessionReconnectFlowID(id),
            event: "model.reconnect.begin",
            fields: [
                "source": source.traceLabel,
                "workspaceID": id.uuidString,
            ]
        )
        reconnectLog.record("reconnect.begin", [
            ("session", VoiceMuxReconnectLog.sessionTag(id)),
            ("source", source.traceLabel),
        ])
        VoiceMuxLog.info(.reconnect, "begin", [
            "session": VoiceMuxReconnectLog.sessionTag(id), "source": source.traceLabel,
        ])
        cancelLibrarySSHPrewarm()
        closePreparedTransport(for: id)
        closePreparedTransports(
            forServerID: currentSession.target.server.id,
            excludingWorkspaceID: id
        )
        guard let session = VoiceMuxActiveSessionCollection.runtimeReplacementSession(
            workspaceID: id,
            source: source,
            in: activeSessions
        ) else {
            return reconnectFoundNoSession(id, source: source)
        }
        prepareTmuxTransport(for: session.target, reason: .reconnect)
        keepLastScreen(of: currentSession, reconnectingFrom: source)
        replaceTerminalRuntime(for: session)
        updateActiveSessions { VoiceMuxActiveSessionCollection.replaceRuntime(with: session, in: &$0) }
        setState(.terminal(id))
        applyCurrentAppLifecyclePhase(to: session)
        GhosttyRuntimeTrace.flowEvent(
            sessionReconnectFlowID(id),
            event: "model.reconnect.recreated",
            fields: [
                "instanceID": session.instanceID.uuidString,
                "source": source.traceLabel,
                "workspaceID": id.uuidString,
            ]
        )
    }

    func makeTransport(for target: SessionTarget) -> any TmuxControlTransport {
        preparedTransportCoordinator.claimOrCreateTransport(for: target)
    }

    /// Gives each session on `serverID` (every session when nil) its server's effective settings.
    func applyTerminalSettingsToActiveSessions(onServer serverID: SavedServer.ID? = nil) {
        updateActiveSessions { sessions in
            VoiceMuxActiveSessionCollection.refreshTerminalSettings(in: &sessions, onServer: serverID) { server in
                effectiveTerminalSettings(serverID: server.id)
            }
        }

        for session in activeSessions where serverID == nil || session.target.server.id == serverID {
            let key = TerminalRuntimeAttemptKey(session: session)
            guard let runtime = terminalRuntimes[key] else { continue }
            do {
                try runtime.applyTerminalSettings(session.target.terminalSettings)
            } catch {
                VoiceMuxLog.error(.settings, "terminalSettings.applyFailed", error: error)
            }
        }
    }

    /// A runtime's target is fixed when it's made, so a disconnected one is replaced to take the
    /// server's new profile.
    func refreshDisconnectedTerminalRuntimes(serverID: SavedServer.ID) {
        for session in activeSessions where session.target.server.id == serverID {
            let key = TerminalRuntimeAttemptKey(session: session)
            guard terminalRuntimes[key]?.isDisconnected == true else { continue }
            replaceTerminalRuntime(for: session)
            applyCurrentAppLifecyclePhase(to: session)
        }
    }

    func terminalRuntime(for session: ActiveTerminalSession) -> TerminalRuntime {
        let key = TerminalRuntimeAttemptKey(session: session)
        guard let runtime = terminalRuntimes[key] else {
            preconditionFailure("Missing terminal runtime for active runtime attempt")
        }
        return runtime
    }

    func hasTerminalRuntime(for session: ActiveTerminalSession) -> Bool {
        terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] != nil
    }

    func closePreparedTransport(for workspaceID: SavedWorkspace.ID) {
        preparedTransportCoordinator.remove(workspaceID: workspaceID)
    }

    func closePreparedTransports(forServerID serverID: SavedServer.ID) {
        closePreparedTransports(forServerID: serverID, excludingWorkspaceID: nil)
    }

    func closePreparedTransports(
        forServerID serverID: SavedServer.ID,
        excludingWorkspaceID: SavedWorkspace.ID?
    ) {
        preparedTransportCoordinator.remove(
            serverID: serverID,
            excludingWorkspaceID: excludingWorkspaceID
        )
    }

    func activate(
        server: SavedServer,
        workspace: SavedWorkspace,
        sshAuth: ResolvedSSHAuth,
        opening: SessionOpening = .attach
    ) {
        let flow = sessionOpenFlowID(workspace.id)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.activate.begin",
            fields: [
                "server": server.displayName,
                "session": workspace.sessionName,
                "workspaceID": workspace.id.uuidString,
            ]
        )
        cancelLibrarySSHPrewarm()
        closePreparedTransports(forServerID: server.id, excludingWorkspaceID: workspace.id)
        var target = target(server: server, workspace: workspace, sshAuth: sshAuth)
        target.opening = opening
        let activeSession = ActiveTerminalSession(target: target)
        prepareTmuxTransport(for: target, reason: .activation)
        replaceTerminalRuntime(for: activeSession)
        updateActiveSessions {
            VoiceMuxActiveSessionCollection.upsertActivatedSession(
                activeSession,
                in: &$0
            )
        }

        setState(.terminal(workspace.id))
        applyCurrentAppLifecyclePhase(to: activeSession)
        GhosttyRuntimeTrace.flowEvent(
            flow,
            event: "model.activate.end",
            fields: [
                "activeSessions": "\(activeSessions.count)",
                "workspaceID": workspace.id.uuidString,
            ]
        )
    }

    private func replaceTerminalRuntime(for session: ActiveTerminalSession) {
        let previous = terminalRuntimes.first(where: {
            $0.key.workspaceID == session.id
        })?.value
        stopTerminalRuntimes(workspaceID: session.id, reason: .replacedByNewAttempt)
        let key = TerminalRuntimeAttemptKey(session: session)
        let onRuntimeStateChange: (TerminalRuntimeStateUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            _ = self.handleTerminalRuntimeStateUpdate(update)
        }
        let runtime: TerminalRuntime
        switch session.target.workspace.backend {
        case .tmux:
            // Carry the previous attempt's viewport into the replacement so
            // it attaches already sized (captures land at this width).
            var carriedClientSize: TmuxSessionController.ClientSize?
            // Whether that size was for a split window, so the replacement keeps it until tmux's topology comes.
            var carriedWindowIsSplit: Bool?
            // tmux keeps no kitty image data, so the new client takes the images the previous one was sent. The
            // previous controller keeps its client for it past its own stop (`TmuxSessionController.takeKittyImages`).
            var kittyImageSource: TmuxSessionController?
            // The debug stream's unsent lines go on in the replacement.
            var debugInbox: TmuxDebugLineInbox?
            if case .tmux(let previousModel)? = previous {
                debugInbox = previousModel.debugChannel?.inbox
                carriedClientSize = previousModel.carriedClientSize
                carriedWindowIsSplit = previousModel.clientSizePolicy?.isSplit
                kittyImageSource = previousModel.session?.controller
                if kittyImageSource == nil {
                    // Stopped before it was replaced, so its client and the kitty uploads in it are gone.
                    VoiceMuxLog.warning(.reconnect, "kittyImages.carrySkipped", ["reason": "no_source", "hops": 0])
                }
            }
            // A cold attach goes by how the window was last seen, as a reconnect goes by its old session's.
            carriedWindowIsSplit = carriedWindowIsSplit ?? windowSplitMemory.isSplit(workspaceID: session.id)
            let transportFactory: TmuxScreenModel.TransportFactory = { [preparedTransportCoordinator] target in
                preparedTransportCoordinator.claimOrCreateTransport(for: target)
            }
            let screen = terminalScreenModelFactory(
                session.target,
                session.instanceID,
                transportFactory,
                onRuntimeStateChange,
                carriedClientSize,
                kittyImageSource
            )
            screen.carriedWindowIsSplit = carriedWindowIsSplit
            let workspaceID = session.id
            screen.onShownWindowSplit = { [windowSplitMemory] isSplit in
                windowSplitMemory.remember(isSplit, workspaceID: workspaceID)
            }
            wireServerCallbacks(of: screen, for: session)
            applyDebugShare(to: screen, for: session, carrying: debugInbox)
            runtime = .tmux(screen)
        }
        terminalRuntimes[key] = runtime
        runtime.setSelected(state == .terminal(session.id))
        refreshAgentContext()
    }

    /// What the screen hears of its tmux server and session that matters beyond it: the server's config and sessions,
    /// the session's renames, the shell history hook and the focused pane's app.
    private func wireServerCallbacks(of screen: TmuxScreenModel, for session: ActiveTerminalSession) {
        let serverID = session.target.server.id
        let workspaceID = session.id
        screen.onTmuxOptions = { [weak self] options in
            self?.receiveTmuxOptions(options, serverID: serverID)
        }
        screen.onTmuxConfigReadResult = { [weak self] result in
            self?.tmuxConfigReads.noteRead(result, serverID: serverID)
        }
        screen.onSessionsChanged = { [weak self] in self?.tmuxSessionsChanged(serverID: serverID) }
        screen.onSessionRenamed = { [weak self] name in self?.followSessionRename(workspaceID, to: name) }
        // From the start, not once the screen is drawn: a refusal that comes first would be lost.
        screen.onShellHistoryHookSupport = { [weak self] supported in
            self?.setShellHistoryHookSupport(supported, serverID: serverID)
        }
        // The toolbar draws from the focused pane's app, so the screen redraws when it changes.
        screen.onFocusedPaneAppChange = { [weak self] in self?.focusedPaneAppRevision &+= 1 }
        screen.applyPaneAppConfig(tmuxConfigs[serverID])
        screen.setUsesTmuxConfig((library.server(id: serverID) ?? session.target.server).usesTmuxConfig)
    }

    /// The root shows the selected session, outside Home; another session and Home hide it, and the
    /// sheets over it don't.
    func reconcileRuntimeSelection() {
        for session in activeSessions {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?
                .setSelected(state == .terminal(session.id))
        }
    }

    func stopTerminalRuntimes(
        workspaceID: SavedWorkspace.ID,
        reason: TerminalRuntimeStopReason = .sessionEnded
    ) {
        stopTerminalRuntimes(reason: reason) { key, _ in
            key.workspaceID == workspaceID
        }
    }

    func stopTerminalRuntimes(serverID: SavedServer.ID) {
        stopTerminalRuntimes { key, _ in
            return activeSessions.contains {
                $0.id == key.workspaceID && $0.target.server.id == serverID
            }
        }
    }

    func stopAllTerminalRuntimes() {
        stopTerminalRuntimes { _, _ in true }
    }

    func stopTerminalRuntimes(
        reason: TerminalRuntimeStopReason = .sessionEnded,
        where shouldStop: (TerminalRuntimeAttemptKey, TerminalRuntime) -> Bool
    ) {
        let removed = terminalRuntimes.filter(shouldStop)
        for key in removed.keys {
            terminalRuntimes[key] = nil
        }
        // A session that ends takes its kept terminal with it. A new attempt leaves it to the reconnect.
        if reason == .sessionEnded {
            for key in removed.keys {
                thawLastScreen(key.workspaceID, reason: "session_ended")
            }
        }
        for runtime in removed.values {
            // Teardown ordering (surface unregister/free before terminal
            // release, link before controller) is owned by the model; the
            // task retains it until shutdown completes.
            Task { await runtime.stop(reason) }
        }
    }

    func transitionToFailed(_ error: any Error) {
        VoiceMuxLog.error(.app, "failed", ["sessions": activeSessions.count], error: error)
        finishSetupSession(currentSetupID)
        stopAllTerminalRuntimes()
        updateActiveSessions { $0.removeAll() }
        setState(.failed(String(describing: error)))
    }

    func prepareTmuxTransport(
        for target: SessionTarget,
        reason: VoiceMuxPreparedTransportPrepareReason
    ) {
        preparedTransportCoordinator.prepareTransport(for: target, reason: reason)
    }
}
