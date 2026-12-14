import Foundation

/// Follows each pane's `@agent_active`, which `tmux-agent-status` sets as a coding agent starts work, waits for a
/// response or goes idle, so the navigation menu's dots and the Dynamic Island change with it, in sessions on
/// screen or not.
///
/// Once the session is attached it subscribes to the option for every pane (`refresh-client -B`, tmux 3.2 and
/// later), with the pane's id in the value, since tmux's report names the subscription and not the pane. tmux 3.1
/// refuses it; the states then come only with the titles reads, as before. A detach drops the subscription with
/// the attach it belongs to; the next attach subscribes again.
@MainActor
final class TmuxAgentStateMonitor {
    nonisolated static let subscriptionName = "voicemux-agent"
    nonisolated static let subscribeCommand = "refresh-client -B '\(subscriptionName):%*:#{pane_id} #{@agent_active}'"

    /// A pane's agent state as tmux reports it; nil for a pane with no agent (the option unset or not 0, 1 or 2).
    var onChange: (@MainActor (TmuxPaneID, TerminalPaneAgentState?) -> Void)?
    var run: @MainActor (String) async throws -> String

    /// The session has finished attaching.
    var isAttached = false { didSet { if isAttached != oldValue { reconcile() } } }

    private enum Phase { case idle, subscribing, subscribed, refused }
    private var phase = Phase.idle
    private var generation = 0
    private let logRefusal: (any Error) -> Void
    private let logFailure: (any Error) -> Void

    init(
        run: @escaping @MainActor (String) async throws -> String,
        logRefusal: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.log(.info, .tmux, "agentState.subscriptionRefused", pairs: [], error: error)
        },
        logFailure: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.error(.tmux, "agentState.subscribeFailed", error: error)
        }
    ) {
        self.run = run
        self.logRefusal = logRefusal
        self.logFailure = logFailure
    }

    /// A subscription's new value, `%<id> <state>`.
    func subscriptionChanged(name: String, value: String) {
        guard name == Self.subscriptionName, phase == .subscribed || phase == .subscribing,
              let (pane, raw) = TmuxShellHistoryMonitor.parse(value)
        else { return }
        onChange?(pane, TerminalPaneAgentState(tmuxValue: raw))
    }

    private func reconcile() {
        if isAttached {
            guard phase == .idle else { return }
            subscribe()
        } else {
            // The subscription went with the attach.
            generation += 1
            phase = .idle
        }
    }

    private func subscribe() {
        generation += 1
        let token = generation
        phase = .subscribing
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.run(Self.subscribeCommand)
                guard token == self.generation else { return }
                self.phase = .subscribed
            } catch {
                guard token == self.generation else { return }
                if case TmuxCommandError.commandFailed = error {
                    self.phase = .refused
                    self.logRefusal(error)
                } else if error is CancellationError {
                    self.phase = .idle
                } else {
                    self.phase = .refused
                    self.logFailure(error)
                }
            }
        }
    }
}
