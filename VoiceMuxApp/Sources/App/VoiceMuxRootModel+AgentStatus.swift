import Combine
import UIKit

/// Feeds the agent status Live Activity from the attached sessions: each one's agent states, read again whenever
/// its adapter changes, and the app going to and from the background.
@MainActor
final class AgentStatusActivityBridge {
    let controller: AgentStatusActivityController
    /// Each session's adapter, followed by the runtime it belongs to.
    private var observations: [TerminalRuntimeAttemptKey: AnyCancellable] = [:]
    private var notifications: [any NSObjectProtocol] = []
    private var isReadPending = false
    private weak var model: VoiceMuxRootModel?

    init(controller: AgentStatusActivityController, model: VoiceMuxRootModel) {
        self.controller = controller
        self.model = model
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { controller.appDidEnterBackground(remaining: Self.backgroundWindow()) }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { controller.appWillEnterForeground() }
            },
            center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { controller.appWillTerminate() }
            }
        ]
        Task { await controller.launched() }
    }

    // Not `isolated deinit`, for the reason `GhosttyComposerModel`'s gives. The bridge is released on the main thread.
    deinit {
        MainActor.assumeIsolated {
            for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        }
    }

    /// The time the app has before iOS may suspend it. With the audio mode keeping it running, iOS reports no
    /// end; the stale date is then five minutes out and moved on while the app stays connected.
    static func backgroundWindow() -> TimeInterval {
        let remaining = UIApplication.shared.backgroundTimeRemaining
        return remaining.isFinite && remaining < 3600 ? remaining : 300
    }

    /// Reads the sessions on the next turn, once for any number of changes in this one: an adapter announces a
    /// change before it lands.
    func sessionsMayHaveChanged() {
        guard !isReadPending else { return }
        isReadPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isReadPending = false
            read()
        }
    }

    private func read() {
        guard let model else { return }
        var adapters: [TerminalRuntimeAttemptKey: TmuxTerminalScreenAdapter] = [:]
        let snapshots = model.activeSessions.map { session in
            let key = TerminalRuntimeAttemptKey(session: session)
            guard case .tmux(let screen)? = model.terminalRuntimes[key] else {
                return AgentStatusSessionSnapshot(id: session.id, states: [], isCurrent: false)
            }
            let adapter = screen.terminalScreenAdapter
            adapters[key] = adapter
            return AgentStatusSessionSnapshot(
                id: session.id,
                states: Array(adapter.paneAgentStates.values),
                isCurrent: session.runtimeState == .connected && adapter.hasPaneNames
            )
        }
        observations = observations.filter { adapters[$0.key] != nil }
        for (key, adapter) in adapters where observations[key] == nil {
            observations[key] = adapter.objectWillChange.sink { [weak self] _ in self?.sessionsMayHaveChanged() }
        }
        controller.sessionsChanged(snapshots)
    }
}

extension VoiceMuxRootModel {
    /// Shows the agents' status in a Live Activity from now on. The app does this once at launch; tests don't.
    func startAgentStatus(client: (any AgentStatusActivityClient)? = nil) {
        guard agentStatus == nil else { return }
        let client = client ?? ActivityKitAgentStatusClient { [weak self] in
            AgentOrb.colors(theme: self?.onScreenTerminalSettings.theme)
        }
        agentStatus = AgentStatusActivityBridge(controller: AgentStatusActivityController(client: client), model: self)
        agentStatus?.sessionsMayHaveChanged()
    }
}
