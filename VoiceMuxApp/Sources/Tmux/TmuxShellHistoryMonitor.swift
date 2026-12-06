import Foundation

/// Follows each pane's `@voicemux-hist`, which the plugin's prompt hook (`voicemux shell-hook`) bumps before every
/// prompt, so the history menu reads a pane again as soon as its shell has run a command.
///
/// Once the session is attached it subscribes to the option for every pane (`refresh-client -B`, tmux 3.2 and
/// later), with the pane's id in the value, since tmux's report names the subscription and not the pane. tmux 3.1
/// refuses it; the history then keeps its timer alone. A detach drops the subscription with the attach it belongs
/// to; the next attach subscribes again.
@MainActor
final class TmuxShellHistoryMonitor {
    nonisolated static let subscriptionName = "voicemux-hist"
    nonisolated static let subscribeCommand = "refresh-client -B '\(subscriptionName):%*:#{pane_id} #{@voicemux-hist}'"
    nonisolated static let unsubscribeCommand = "refresh-client -B '\(subscriptionName)'"

    /// A pane's `@voicemux-hist` as tmux reports it: empty for a pane whose shell has no hook.
    var onBump: (@MainActor (TmuxPaneID, String) -> Void)?
    /// Whether the server can run the prompt hook: true once tmux takes the subscription, false when it refuses it
    /// (tmux before 3.2). Anything else (a lost connection) says nothing.
    var onHookSupport: (@MainActor (Bool) -> Void)?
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
            VoiceMuxLog.info(.tmux, "shellHistory.subscriptionRefused", ["error": String(describing: error)])
        },
        logFailure: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.error(.tmux, "shellHistory.subscribeFailed", error: error)
        }
    ) {
        self.run = run
        self.logRefusal = logRefusal
        self.logFailure = logFailure
    }

    /// The pane and value in one report, `%<id> <value>`; nil for anything else.
    nonisolated static func parse(_ value: String) -> (TmuxPaneID, String)? {
        guard value.hasPrefix("%") else { return nil }
        let rest = value.dropFirst()
        let id = rest.prefix { $0.isNumber }
        guard !id.isEmpty, let raw = UInt64(id) else { return nil }
        let after = rest.dropFirst(id.count)
        let bump = after.hasPrefix(" ") ? after.dropFirst() : after
        return (TmuxPaneID(rawValue: raw), bump.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A subscription's new value.
    func subscriptionChanged(name: String, value: String) {
        guard name == Self.subscriptionName, phase == .subscribed || phase == .subscribing,
              let (pane, bump) = Self.parse(value)
        else { return }
        onBump?(pane, bump)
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
                self.onHookSupport?(true)
            } catch {
                guard token == self.generation else { return }
                if case TmuxCommandError.commandFailed = error {
                    self.phase = .refused
                    self.logRefusal(error)
                    self.onHookSupport?(false)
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
