import Foundation

/// Follows each pane's `pane_dead`, so a pane whose program exited under `remain-on-exit on` shows what tmux shows.
/// tmux tells a control client nothing when the program exits: it draws its "Pane is dead" line into the pane's
/// screen, which no `%output` carries, and `respawn-pane` resets that screen without a clear in the output either.
/// When a pane's value changes the monitor asks for the pane's screen again (`onRecapture`).
///
/// Once the session is attached it subscribes for every pane (`refresh-client -B`, tmux 3.2 and later), with the
/// pane's id in the value, since tmux's report names the subscription and not the pane. tmux reports each pane's
/// value once at first, which the attach's own capture already shows, so only a change from a value it reported
/// before asks again. tmux 3.1 refuses the subscription; a dead pane then shows its last output, as before. A detach
/// drops the subscription with the attach it belongs to, and the values with it; the next attach subscribes again.
@MainActor
final class TmuxPaneDeadMonitor {
    nonisolated static let subscriptionName = "voicemux-dead"
    nonisolated static let subscribeCommand = "refresh-client -B '\(subscriptionName):%*:#{pane_id} #{pane_dead}'"

    /// A pane died or came back: its screen is to be read from tmux again.
    var onRecapture: (@MainActor (TmuxPaneID) -> Void)?
    var run: @MainActor (String) async throws -> String

    /// The session has finished attaching.
    var isAttached = false { didSet { if isAttached != oldValue { reconcile() } } }

    private enum Phase { case idle, subscribing, subscribed, refused }
    private var phase = Phase.idle
    private var generation = 0
    /// Each pane's last reported value: whether it is dead.
    private var isDead: [TmuxPaneID: Bool] = [:]
    private let logRefusal: (any Error) -> Void
    private let logFailure: (any Error) -> Void

    init(
        run: @escaping @MainActor (String) async throws -> String,
        logRefusal: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.log(.info, .tmux, "paneDead.subscriptionRefused", pairs: [], error: error)
        },
        logFailure: @escaping (any Error) -> Void = { error in
            VoiceMuxLog.error(.tmux, "paneDead.subscribeFailed", error: error)
        }
    ) {
        self.run = run
        self.logRefusal = logRefusal
        self.logFailure = logFailure
    }

    /// A subscription's new value, `%<id> <0 or 1>`.
    func subscriptionChanged(name: String, value: String) {
        guard name == Self.subscriptionName, phase == .subscribed || phase == .subscribing,
              let (pane, raw) = TmuxShellHistoryMonitor.parse(value), raw == "0" || raw == "1"
        else { return }
        let dead = raw == "1"
        let was = isDead.updateValue(dead, forKey: pane)
        guard let was, was != dead else { return }
        VoiceMuxLog.info(.tmux, "paneDead.changed", ["pane": pane.rawValue, "dead": dead])
        onRecapture?(pane)
    }

    private func reconcile() {
        if isAttached {
            guard phase == .idle else { return }
            subscribe()
        } else {
            // The subscription went with the attach.
            generation += 1
            phase = .idle
            isDead = [:]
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
