import Combine
import Foundation
import SwiftUI

// The app's lifecycle phase and the runtimes' state updates, and their logs.
extension VoiceMuxRootModel {
    /// What follows the state (`state`'s didSet): the runtimes shown, the agent's context, the composer's draft, the
    /// settings on screen and the server last shown, and input held for a terminal that just came on screen.
    func stateDidChange(from oldValue: State) {
        reconcileRuntimeSelection()
        refreshAgentContext()
        refreshComposerDraftPane()
        followOnScreenTerminalSettings()
        rememberShownServer()
        if case .terminal(let id) = state, oldValue != state {
            offerHeldInputIfSelected(id)
        }
        if let timed = unreachableRetry.workspaceID, state != .terminal(timed) {
            unreachableRetry.stop()
        }
    }

    /// Whether the terminal can be seen: the app is in the foreground and the voice screen doesn't cover it. A
    /// pane draws its first frame, and so takes input, only then; one already drawn keeps taking input.
    var terminalIsOnScreen: Bool {
        (currentAppLifecyclePhase ?? .active) == .active && agent.presentation != .voice
    }

    func handleTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate
    ) -> ActiveSessionRuntimeTransitionOutcome {
        let update = Self.markingOffline(update, isNetworkUsable: networkPathObserver.isUsable)
        // Read before the sessions are held for the update, as the call's arguments were.
        let source = automaticReconnectSource(for: update)
        let outcome = updateActiveSessions {
            VoiceMuxActiveSessionCollection.applyRuntimeStateUpdate(update, to: &$0, requestedReconnectSource: source)
        }
        traceTerminalRuntimeStateUpdate(update, outcome: outcome)
        logTerminalRuntimeStateUpdate(update, outcome: outcome)
        followSessionList(after: update, outcome: outcome)
        followUnreachableRetry(after: update, outcome: outcome)
        thawLastScreenIfSettledFailure(update, outcome: outcome)
        settleForegroundReconnectOwed(update, outcome: outcome)
        if case .automaticReconnectStarted(let source, _) = outcome {
            reconnectActiveSession(update.workspaceID, source: source)
        }
        return outcome
    }

    /// A session that connected is in its server's list, and its screen and held input come back; one that ended
    /// isn't, so the list is checked again.
    private func followSessionList(
        after update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        switch outcome {
        case .applied(.connected),
             .automaticReconnectStarted(_, .connected),
             .automaticReconnectSkipped(_, .connected):
            if let session = VoiceMuxActiveSessionCollection.session(
                update.workspaceID,
                in: activeSessions
            ) {
                sessionConnected(session)
            }
        case .applied(.disconnected(let reason)) where reason.kind == .sessionEnded:
            // The server's list no longer has it.
            if let session = VoiceMuxActiveSessionCollection.session(update.workspaceID, in: activeSessions) {
                refreshSessions(for: session.target.server.id)
            }
        case .missingSession, .staleInstance, .applied,
             .automaticReconnectStarted, .automaticReconnectSkipped:
            break
        }
    }

    /// `session` connected: its held input, its tmux viewport, and its place in its server's session list.
    private func sessionConnected(_ session: ActiveTerminalSession) {
        // The last screen stays until the new screen draws (`handleReconnectedScreenDrawn`). What was
        // typed while offline then goes to the composer, to be sent only if the user sends it.
        offerHeldInputIfSelected(session.id)
        // Only a tmux session has a viewport to claim.
        if case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)] {
            claimActiveTmuxViewportIfSelectedAndActive(model, for: session)
        }
        let serverID = session.target.server.id
        let backend = session.target.workspace.backend
        var discovery = sessionDiscovery(for: serverID)
        let previousPhase = discovery[backend].phase
        discovery[backend] = discovery[backend]
            .confirmingExistingSession(named: session.target.workspace.sessionName)
        setSessionDiscovery(discovery, for: serverID)
        if previousPhase == .failed || discovery.hasIdleBackend {
            refreshSessions(for: serverID)
        }
    }

    /// A session that settles failed, with no retry coming, drops its last screen under the error panel. What
    /// was typed stays, for a manual reconnect to offer. In the background a retry is still to come: returning
    /// to the foreground tries again, and that retry shows the last screen under its pill. A failure waiting for
    /// the user (`keepsLastScreen`) keeps it behind its card, as a still.
    private func thawLastScreenIfSettledFailure(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        switch outcome {
        case .applied(.disconnected(let reason)), .automaticReconnectSkipped(_, .disconnected(let reason)):
            let foregroundRetryComing = currentAppLifecyclePhase != .active && reason.allowsForegroundReconnect
            if reason.keepsLastScreen {
                keepLastScreenBehindCard(update.workspaceID)
            } else if !foregroundRetryComing {
                thawLastScreen(update.workspaceID, reason: "settled_failure")
            }
        default:
            break
        }
    }

    /// Swaps a kept live terminal behind the card for a still of it, releasing it. Away from the screen no still
    /// can be taken, so the kept terminal stays until the app is back (`takeStillsOwedOnReturn`).
    private func keepLastScreenBehindCard(_ id: SavedWorkspace.ID) {
        guard let carryover = reconnectCarryovers[id], carryover.liveTerminal != nil else { return }
        guard currentAppLifecyclePhase == .active else {
            carryover.takesStillOnReturn = true
            return
        }
        settleBehindCard(id, carryover)
    }

    /// With no still to take (the kept terminal off screen) the last screen goes, as for any other failure.
    private func settleBehindCard(_ id: SavedWorkspace.ID, _ carryover: GhosttyReconnectCarryover) {
        guard !carryover.settleToStill() else { return }
        VoiceMuxLog.error(.reconnect, "lastScreen.noStillBehindCard", ["reason": "kept_terminal_not_on_screen"])
        thawLastScreen(id, reason: "no_still_behind_card")
    }

    /// Back in the foreground, the stills owed by cards that settled while the app was away are taken once the
    /// kept terminals are on screen again, tried every tenth of a second for two seconds.
    private func takeStillsOwedOnReturn() {
        for (id, carryover) in reconnectCarryovers where carryover.takesStillOnReturn {
            carryover.stillTries += 1
            takeOwedStill(id, carryover, tries: carryover.stillTries, triesLeft: 20)
        }
    }

    private func takeOwedStill(
        _ id: SavedWorkspace.ID, _ carryover: GhosttyReconnectCarryover, tries: Int, triesLeft: Int
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak carryover] in
            // Gone away again, the next return tries anew; a later return's tries replace these.
            guard let self, let carryover, carryover.takesStillOnReturn, carryover.liveTerminal != nil,
                  carryover.stillTries == tries, self.reconnectCarryovers[id] === carryover,
                  self.currentAppLifecyclePhase == .active
            else { return }
            if triesLeft > 0, !carryover.settleToStill() {
                self.takeOwedStill(id, carryover, tries: tries, triesLeft: triesLeft - 1)
            } else if triesLeft == 0 {
                self.settleBehindCard(id, carryover)
            }
        }
    }

    /// A foreground retry that started, or a session connected in the foreground, owes no retry on the return to
    /// the foreground.
    private func settleForegroundReconnectOwed(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        switch outcome {
        case .automaticReconnectStarted(.foreground, _):
            foregroundReconnectOwed.remove(update.workspaceID)
        case .applied(.connected), .automaticReconnectStarted(_, .connected), .automaticReconnectSkipped(_, .connected):
            // Back and connected in the foreground: nothing is owed. Connected in the background, the return is
            // still to come.
            if currentAppLifecyclePhase == .active {
                foregroundReconnectOwed.remove(update.workspaceID)
            }
        default:
            break
        }
    }

    /// The app went to the background: every session reconnects when it comes back, and none is timed meanwhile.
    private func noteBackgroundForReconnects() {
        hasBeenInBackground = true
        unreachableRetry.stop()
        foregroundReconnectOwed = Set(activeSessions.map(\.id))
        for index in activeSessions.indices {
            updateActiveSessions { $0[index].allowForegroundReconnect() }
        }
    }

    func handleAppLifecyclePhase(_ phase: GhosttyAppLifecyclePhase) {
        if phase != currentAppLifecyclePhase {
            reconnectLog.record("phase", [("phase", "\(phase)")])
            VoiceMuxLog.info(.app, "lifecycle.phase", [
                "phase": "\(phase)", "sessions": activeSessions.count,
                "footprint_mb": VoiceMuxSystemConditionLog.footprintMegabytes(),
            ])
        }
        rereadAgentConfigurationIfComingToTheFront(phase)
        currentAppLifecyclePhase = phase
        if phase == .background {
            // The app may not come back: what was logged, and the draft being written, reach the disk now.
            VoiceMuxLog.flush()
            composerDrafts?.flush()
            noteBackgroundForReconnects()
            cancelAllSessionRefreshes()
            endAgentConversationForBackground()
            // The audio background mode keeps the app running, so dictation would keep recording.
            Task { [composer] in await composer.finishDictation() }
        }
        // A connection can die silently while the app is suspended (the network changed, a router dropped it), and
        // a tmux session would otherwise find out only when TCP gives up, minutes later. Offline, the check waits
        // for the network to come back (the path observer runs it then).
        if phase == .active, hasBeenInBackground, networkPathObserver.isUsable {
            hasBeenInBackground = false
            let dependencies = dependencies
            Task { await dependencies.checkSSHConnections(reason: "foreground") }
        }
        // Going to the background cancels discovery, leaving a server's first check undone; it resumes on return.
        if phase == .active {
            agent.showEndLineAfterBackground()
            for server in library.servers where sessionDiscovery(for: server.id).hasIdleBackend {
                refreshSessions(for: server.id)
            }
        }
        let runtimes = Array(terminalRuntimes.values)
        for runtime in runtimes {
            runtime.handleAppLifecyclePhase(phase)
        }
        for carryover in reconnectCarryovers.values {
            carryover.liveTerminal?.setAppActive(phase == .active)
        }
        if phase == .active { takeStillsOwedOnReturn() }

        guard phase == .active,
              connectionSetup == nil,
              case .terminal(let selectedID) = state,
              let session = VoiceMuxActiveSessionCollection.session(
                  selectedID,
                  in: activeSessions
              ),
              case .tmux(let model)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
        else { return }
        model.terminalScreenAdapter.reclaimActiveTmuxViewport()
    }

    private func claimActiveTmuxViewportIfSelectedAndActive(
        _ model: TmuxScreenModel,
        for session: ActiveTerminalSession
    ) {
        guard currentAppLifecyclePhase == .active,
              connectionSetup == nil,
              state == .terminal(session.id)
        else { return }
        model.terminalScreenAdapter.claimActiveTmuxViewportIfNeeded()
    }

    func applyCurrentAppLifecyclePhase(to session: ActiveTerminalSession) {
        if let currentAppLifecyclePhase {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?
                .handleAppLifecyclePhase(currentAppLifecyclePhase)
        }
    }

    private func logTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        let outcomeLabel: String = switch outcome {
        case .missingSession: "missing_session"
        case .staleInstance: "stale"
        case .applied: "applied"
        case .automaticReconnectStarted(let source, _): "reconnect_started_\(source.traceLabel)"
        case .automaticReconnectSkipped(let source, _): "reconnect_skipped_\(source.traceLabel)"
        }
        if case .automaticReconnectSkipped(let source, _) = outcome {
            let tries = VoiceMuxActiveSessionCollection.session(update.workspaceID, in: activeSessions)?
                .automaticReconnectTries[source] ?? 0
            VoiceMuxLog.warning(.tmux, "reconnect.autoSkipped", ["source": source.traceLabel, "tries": tries])
        }
        // Readiness reports come with every redraw while connecting; only those that change the outcome matter.
        if update.source == .readiness, case .applied = outcome, update.state != .connected { return }
        reconnectLog.record("runtimeState", [
            ("session", VoiceMuxReconnectLog.sessionTag(update.workspaceID)),
            ("source", update.source.traceLabel),
            ("state", update.state.traceLabel),
            ("outcome", outcomeLabel),
            ("frame", reconnectCarryovers[update.workspaceID]?.hasFrozenFrame == true ? "kept" : "none"),
        ])
    }

    private func traceTerminalRuntimeStateUpdate(
        _ update: TerminalRuntimeStateUpdate,
        outcome: ActiveSessionRuntimeTransitionOutcome
    ) {
        switch outcome {
        case .missingSession:
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.missingSession",
                fields: ["instanceID": update.instanceID.uuidString]
            )
        case .staleInstance(let currentInstanceID, let staleInstanceID):
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.stale",
                fields: [
                    "currentInstanceID": currentInstanceID.uuidString,
                    "staleInstanceID": staleInstanceID.uuidString,
                ]
            )
        case .applied(let state),
             .automaticReconnectStarted(_, let state),
             .automaticReconnectSkipped(_, let state):
            var fields = [
                "instanceID": update.instanceID.uuidString,
                "source": update.source.traceLabel,
                "state": state.traceLabel,
                "workspaceID": update.workspaceID.uuidString,
            ]
            // Most kinds have the same words on the session's screen each time; this is what went wrong.
            if let reason = state.disconnectedReason {
                fields["reason"] = reason.message
            }
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionOpenFlowID(update.workspaceID),
                event: "model.runtimeState.applied",
                fields: fields
            )
        }

        if case .automaticReconnectSkipped(let source, _) = outcome {
            GhosttyRuntimeTrace.flowEventIfActive(
                sessionReconnectFlowID(update.workspaceID),
                event: "model.reconnect.autoSkipped",
                fields: [
                    "reason": "already_attempted",
                    "source": source.traceLabel,
                    "workspaceID": update.workspaceID.uuidString,
                ]
            )
        }
    }
}
