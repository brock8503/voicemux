import Foundation
import OSLog

/// Folds the panes' terminal changes into at most one main-thread hop per display frame.
///
/// tmux sends one `%output` per line of a reprint, hundreds a second, and each used to hop to main to read the
/// scroll state and sync the scroll view. The renderer is still woken on every change (by the controller); only the
/// main-thread work waits here. A change after a quiet frame hops at once, so a typed echo isn't delayed; changes
/// within `interval` of the last hop wait for the next one, which then names every pane that changed once.
///
/// Runs on the controller's writer queue; `deliver` runs on main.
final class TmuxPaneChangeCoalescer: @unchecked Sendable {
    struct Scheduler {
        var now: () -> DispatchTime
        /// Runs `work` on the writer queue at `deadline`; the returned closure cancels it.
        var schedule: (_ deadline: DispatchTime, _ work: @escaping @Sendable () -> Void) -> () -> Void
        /// Runs `work` on main.
        var main: (_ work: @escaping @Sendable () -> Void) -> Void
    }

    static let interval: DispatchTimeInterval = .milliseconds(16)
    /// How recent a change dropped for a pane that isn't active still reaches main when main's word that it holds a
    /// redraw comes: tmux sends a reprint right behind the layout change or clear that starts its hold, often in the
    /// same read, so this queue takes it before that word arrives.
    static let heldCatchUp: Duration = .milliseconds(500)

    private let scheduler: Scheduler
    private let deliver: @Sendable (TmuxPaneID) -> Void
    private var dirty: [TmuxPaneID] = []
    private var dirtySet: Set<TmuxPaneID> = []
    /// Panes main holds a redraw over (`TmuxSessionController.notePaneHoldsRedraw`): their changes go to main even
    /// when they aren't the active pane.
    private var heldPanes: Set<TmuxPaneID> = []
    /// Each pane that isn't active: when its change was last dropped, and how many were dropped within `heldCatchUp`
    /// of the one before, for the hold's catch-up. One store a change.
    private var dropped: [TmuxPaneID: (at: DispatchTime, count: Int)] = [:]
    private var lastHop: DispatchTime?
    private var cancelPending: (() -> Void)?
    private var isStopped = false
    private var stats = TmuxOutputSyncStats()

    init(scheduler: Scheduler, deliver: @escaping @Sendable (TmuxPaneID) -> Void) {
        self.scheduler = scheduler
        self.deliver = deliver
    }

    /// `now` lets a test stop the clock, so a burst on the real queues coalesces whatever the machine's load.
    convenience init(
        queue: DispatchQueue,
        now: @escaping () -> DispatchTime = { .now() },
        deliver: @escaping @Sendable (TmuxPaneID) -> Void
    ) {
        self.init(
            scheduler: Scheduler(
                now: now,
                schedule: { deadline, work in
                    let item = DispatchWorkItem(block: work)
                    queue.asyncAfter(deadline: deadline, execute: item)
                    return { item.cancel() }
                },
                main: { work in DispatchQueue.main.async(execute: work) }
            ),
            deliver: deliver
        )
    }

    /// Whether main holds a redraw over `paneID`, so its changes go to main though it isn't the active pane.
    /// Changes dropped for it within `heldCatchUp` go to main now, so the hold counts a reprint already taken: two at
    /// most, one after the other, as a tmux-size hold takes its first change as the pane taking the size (its
    /// recapture, `GhosttyManagedSurface.awaitsResizeChange`) and only the next as output.
    func setHoldsRedraw(_ paneID: TmuxPaneID, _ holds: Bool) {
        guard holds else {
            heldPanes.remove(paneID)
            return
        }
        heldPanes.insert(paneID)
        guard !isStopped, let last = dropped.removeValue(forKey: paneID), isRecent(last.at) else { return }
        let deliver = deliver
        let count = min(last.count, 2)
        scheduler.main { for _ in 0..<count { deliver(paneID) } }
    }

    private func isRecent(_ instant: DispatchTime) -> Bool {
        Double(scheduler.now().uptimeNanoseconds &- instant.uptimeNanoseconds) <= Self.heldCatchUp / .nanoseconds(1)
    }

    /// `paneID`'s terminal changed. A pane that isn't tmux's active one goes to main only while main holds a redraw
    /// over it (`setHoldsRedraw`).
    func paneChanged(_ paneID: TmuxPaneID, isActive: Bool = true) {
        guard !isStopped else { return }
        guard isActive || heldPanes.contains(paneID) else {
            let count = dropped[paneID].map { isRecent($0.at) ? $0.count + 1 : 1 } ?? 1
            dropped[paneID] = (scheduler.now(), count)
            return
        }
        stats.changes += 1
        if dirtySet.insert(paneID).inserted { dirty.append(paneID) }
        guard cancelPending == nil else { return }
        let now = scheduler.now()
        let earliest = lastHop.map { $0 + Self.interval } ?? now
        if earliest <= now {
            hop()
        } else {
            cancelPending = scheduler.schedule(earliest) { [weak self] in
                self?.cancelPending = nil
                self?.hop()
            }
        }
    }

    /// No hop runs after this; changes still pending are dropped with the session.
    func stop() {
        isStopped = true
        cancelPending?()
        cancelPending = nil
        dirty.removeAll()
        dirtySet.removeAll()
        heldPanes.removeAll()
        dropped.removeAll()
    }

    private func hop() {
        guard !isStopped, !dirty.isEmpty else { return }
        let panes = dirty
        dirty.removeAll(keepingCapacity: true)
        dirtySet.removeAll(keepingCapacity: true)
        let now = scheduler.now()
        lastHop = now
        stats.hops += 1
        if let summary = stats.summaryIfDue(at: now) { Self.log(summary) }
        let deliver = deliver
        scheduler.main {
            let state = Self.signposter.beginInterval("Output sync")
            for paneID in panes { deliver(paneID) }
            Self.signposter.endInterval("Output sync", state)
        }
    }

    private static let signposter = OSSignposter(subsystem: "io.github.brock8503.voicemux", category: .pointsOfInterest)

    private static func log(_ summary: TmuxOutputSyncStats.Summary) {
        VoiceMuxLog.debug(.terminal, "output.sync", [
            "changes": summary.changes,
            "hops": summary.hops,
            "syncs": summary.syncs,
            "window_ms": summary.windowMilliseconds,
        ])
    }
}

/// Counts for the `output.sync` line, written at most once a second while output streams.
struct TmuxOutputSyncStats {
    struct Summary: Equatable {
        let changes: Int
        let hops: Int
        let syncs: Int
        let windowMilliseconds: Int
    }

    static let period: UInt64 = 1_000_000_000

    var changes = 0
    var hops = 0
    private var windowStart: DispatchTime?

    mutating func summaryIfDue(at now: DispatchTime, syncs: () -> Int = { GhosttyScrollSyncCounter.shared.take() })
        -> Summary?
    {
        guard let start = windowStart else {
            windowStart = now
            _ = syncs()
            return nil
        }
        let elapsed = now.uptimeNanoseconds &- start.uptimeNanoseconds
        guard elapsed >= Self.period else { return nil }
        let summary = Summary(
            changes: changes,
            hops: hops,
            syncs: syncs(),
            windowMilliseconds: Int(elapsed / 1_000_000)
        )
        changes = 0
        hops = 0
        windowStart = now
        return summary
    }
}

/// How many times pane scroll views synced to their surfaces, for `output.sync`.
final class GhosttyScrollSyncCounter: @unchecked Sendable {
    static let shared = GhosttyScrollSyncCounter()
    private let lock = NSLock()
    private var count = 0

    func note() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    /// The count since the last take.
    func take() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let value = count
        count = 0
        return value
    }
}
