import Foundation

/// Sends tmux the client's size once the screen has settled.
///
/// A rotation, a font change, or the keyboard going down as the phone turns reports several sizes in a row, and
/// every size tmux hears makes every pane reprint. A size waits `quiet` for a newer one, which replaces it; only
/// the last goes. A size back to the one tmux already has sends nothing. A claim of the active viewport goes at
/// once, since it answers the screen coming back to this client.
@MainActor
final class TmuxClientSizeDebouncer {
    struct Scheduler {
        /// Runs `work` on main after `delay` seconds; the returned closure cancels it.
        var schedule: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> () -> Void

        static var main: Scheduler {
            Scheduler { delay, work in
                let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
                return { item.cancel() }
            }
        }
    }

    static let quiet: TimeInterval = 0.15

    private let scheduler: Scheduler
    private let send: (TmuxSessionController.ClientSize, _ claimActiveViewport: Bool) -> Void
    /// The size tmux was last given.
    private var sent: TmuxSessionController.ClientSize?
    private var cancelPending: (() -> Void)?
    private var isStopped = false

    init(
        scheduler: Scheduler = .main,
        send: @escaping (TmuxSessionController.ClientSize, _ claimActiveViewport: Bool) -> Void
    ) {
        self.scheduler = scheduler
        self.send = send
    }

    /// The size tmux started with, given when the client attached rather than sent here.
    func seed(_ size: TmuxSessionController.ClientSize) {
        sent = size
    }

    func request(_ size: TmuxSessionController.ClientSize, claimActiveViewport: Bool = false) {
        guard !isStopped else { return }
        cancelPending?()
        cancelPending = nil
        if claimActiveViewport {
            deliver(size, claimActiveViewport: true)
            return
        }
        guard size != sent else { return }
        cancelPending = scheduler.schedule(Self.quiet) { [weak self] in
            self?.cancelPending = nil
            self?.deliver(size, claimActiveViewport: false)
        }
    }

    /// Nothing is sent after this.
    func stop() {
        isStopped = true
        cancelPending?()
        cancelPending = nil
    }

    private func deliver(_ size: TmuxSessionController.ClientSize, claimActiveViewport: Bool) {
        guard !isStopped else { return }
        sent = size
        send(size, claimActiveViewport)
    }
}
