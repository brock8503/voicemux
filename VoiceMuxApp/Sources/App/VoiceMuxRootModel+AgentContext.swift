import Combine
import Foundation
import SwiftUI

// What the agent and the composer's draft follow: the shown terminal and its focused pane.
extension VoiceMuxRootModel {
    /// Going to the background (a locked screen too) ends the conversation. A voice one ends as its red X ends it,
    /// so its end line is there on return; a text one also hides at once, so the dock doesn't flash its end line.
    func endAgentConversationForBackground() {
        // Standby, and a check-in on its way, end too: the app doesn't come back on by itself.
        agentCheckIn.stop()
        guard agent.phase == .live || agent.phase == .connecting else { return }
        guard agent.mode == .text else {
            Task { [agent] in await agent.endForBackground() }
            return
        }
        agent.presentation = .hidden
        Task { [agent] in await agent.end(reason: "App went to the background") }
    }

    /// Recomputes `agentContext` from what the root shows and tells a live conversation what changed.
    func refreshAgentContext() {
        let shown = shownTerminal()
        if let shown { TmuxPlaceRecorder.app?.arrive(at: shown.session, runtime: shown.runtime, library: library) }
        followAgentContext(of: shown?.runtime)
        // The highlights follow the session and window on screen, which the context follows too.
        agentHighlights.screenChanged()
        let snapshot = shown.map { Self.agentContext(session: $0.session, runtime: $0.runtime) } ?? .home
        guard snapshot != agentContext else { return }
        setAgentContext(snapshot)
        if agent.phase == .live { tellAgentContext() }
    }

    /// Tells the conversation how `agentContext` differs from what it was last told. Updates go one at a
    /// time, in order.
    func tellAgentContext() {
        guard let told = agentContextTold,
              let update = AgentContextBuilder.contextUpdate(from: told, to: agentContext)
        else { return }
        agentContextTold = agentContext
        let previous = agentContextPush
        let conversation = agent.conversation
        agentContextPush = Task { [agent] in
            await previous?.value
            // An update queued for a conversation that has since ended is not for the next one.
            guard agent.conversation == conversation else { return }
            await agent.pushContext(update)
        }
    }

    /// Tells `composerDrafts` which pane is on screen, and follows the shown runtime's tmux server and focused pane.
    func refreshComposerDraftPane() {
        guard let composerDrafts else { return }
        let shown = shownTerminal()
        followComposerDraftPane(of: shown?.runtime)
        let key = shown.flatMap { Self.composerDraftKey(session: $0.session, runtime: $0.runtime) }
        composerDrafts.setKey(key, leftPaneIsGone: Self.composerDraftPaneIsGone(
            composerDrafts.currentKey, arriving: key, runtime: shown?.runtime
        ))
    }

    /// Whether the pane whose draft is in the composer has closed in the tmux server and session now shown.
    static func composerDraftPaneIsGone(
        _ previous: ComposerDraftKey?, arriving key: ComposerDraftKey?, runtime: TerminalRuntime?
    ) -> Bool {
        guard let previous, let key, previous != key,
              previous.serverID == key.serverID, previous.sessionName == key.sessionName,
              previous.tmuxServer == key.tmuxServer,
              case .tmux(let model)? = runtime, let topology = model.session?.topology
        else { return false }
        return !topology.panes.contains { $0.id == previous.pane }
    }

    private func followComposerDraftPane(of runtime: TerminalRuntime?) {
        let runtimeID: ObjectIdentifier? = switch runtime {
        case .tmux(let model)?: ObjectIdentifier(model)
        case nil: nil
        }
        guard runtimeID != composerDraftRuntimeID else { return }
        composerDraftRuntimeID = runtimeID
        let changes: AnyPublisher<Void, Never>? = switch runtime {
        case .tmux(let model)?:
            model.$session
                .map { session -> AnyPublisher<Void, Never> in
                    guard let session else { return Just(()).eraseToAnyPublisher() }
                    return session.$topology.map { _ in () }
                        .merge(with: session.$serverIdentity.map { _ in () })
                        .eraseToAnyPublisher()
                }
                .switchToLatest()
                .eraseToAnyPublisher()
        case nil:
            nil
        }
        // The publishers announce a change before it lands, so the pane is read on the next turn.
        composerDraftObservation = changes?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshComposerDraftPane() }
    }

    /// The focused pane of the shown session, once its tmux server and session are known; nil before, and for a
    /// session whose launch script couldn't say which tmux server it is (one it made itself, or an old tmux).
    static func composerDraftKey(session: ActiveTerminalSession, runtime: TerminalRuntime?) -> ComposerDraftKey? {
        guard case .tmux(let model)? = runtime,
              let tmux = model.session,
              let server = tmux.serverIdentity,
              let topology = tmux.topology,
              let pane = model.focusedPaneID
        else { return nil }
        return ComposerDraftKey(
            serverID: session.target.server.id, sessionName: topology.sessionName, tmuxServer: server, pane: pane
        )
    }

    /// The columns of the shown session's screen, before the terminal width widens them; nil with no session on
    /// screen, or before its screen is measured.
    var focusedScreenColumns: Int? {
        guard case .tmux(let model)? = shownTerminal()?.runtime else { return nil }
        return model.screenColumns
    }

    private func shownTerminal() -> (session: ActiveTerminalSession, runtime: TerminalRuntime?)? {
        guard case .terminal(let id) = state,
              let session = VoiceMuxActiveSessionCollection.session(id, in: activeSessions)
        else { return nil }
        return (session, terminalRuntimes[TerminalRuntimeAttemptKey(session: session)])
    }

    /// What a check-in compares to tell whether anything changed on screen since the quiet began: the shown
    /// session, its active pane's changes (`TmuxTerminalSession.activePaneChangeCount`), and its panes' agent
    /// states. Zero on Home.
    func agentScreenFingerprint() -> Int {
        guard case .tmux(let model)? = shownTerminal()?.runtime else { return 0 }
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(model))
        hasher.combine(model.session?.activePaneChangeCount ?? 0)
        let states = model.terminalScreenAdapter.paneAgentStates
        for pane in states.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            hasher.combine(pane.rawValue)
            hasher.combine(states[pane]?.urgency ?? -1)
        }
        return hasher.finalize()
    }

    /// Follows the shown runtime's focused window and pane, so a move inside a session updates the context.
    private func followAgentContext(of runtime: TerminalRuntime?) {
        let runtimeID: ObjectIdentifier? = switch runtime {
        case .tmux(let model)?: ObjectIdentifier(model)
        case nil: nil
        }
        guard runtimeID != agentContextRuntimeID else { return }
        agentContextRuntimeID = runtimeID
        let changes: AnyPublisher<Void, Never>? = switch runtime {
        case .tmux(let model)?:
            model.$session
                .map { session -> AnyPublisher<Void, Never> in
                    guard let session else { return Just(()).eraseToAnyPublisher() }
                    return session.$topology.map { _ in () }.eraseToAnyPublisher()
                }
                .switchToLatest()
                .eraseToAnyPublisher()
        case nil:
            nil
        }
        // The publishers announce a change before it lands, so the context is read on the next turn.
        agentContextObservation = changes?
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshAgentContext() }
    }

    static func agentContext(session: ActiveTerminalSession, runtime: TerminalRuntime?) -> AgentContextSnapshot {
        var snapshot = AgentContextSnapshot(
            screen: "terminal",
            server: session.target.server.displayName,
            session: session.target.workspace.sessionName
        )
        switch runtime {
        case .tmux(let model)?:
            guard let topology = model.session?.topology else { break }
            snapshot.session = topology.sessionName
            guard let activeWindowID = topology.activeWindowID,
                  let window = topology.windows.first(where: { $0.id == activeWindowID })
            else { break }
            snapshot.window = window.name
            guard let paneID = window.activePaneID,
                  let pane = topology.panes.first(where: { $0.id == paneID })
            else { break }
            snapshot.pane = "%\(paneID)"
            snapshot.paneCommand = pane.currentCommand.isEmpty ? nil : pane.currentCommand
            snapshot.panePath = pane.currentPath.isEmpty ? nil : pane.currentPath
        case nil:
            break
        }
        return snapshot
    }
}
