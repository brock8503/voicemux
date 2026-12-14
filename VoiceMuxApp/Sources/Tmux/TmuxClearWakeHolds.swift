import Foundation

/// The renderer wakes withheld from panes whose output cleared their screen and history, until main has heard of the
/// clear (`TmuxSessionController.holdWakes(afterClearing:)`).
///
/// Main holds the frame a pane shows over the reprint a clear starts, and puts a scrolled-up place back under it,
/// but it hears of the clear by a hop that a busy main runs late, while the feed right behind the clear wakes the
/// renderer at once. Ghostty moves a scrolled-up viewport to the bottom when the clear empties its history, so the
/// renderer drew the pane at its bottom before main held the frame: a dashboard that repaints itself whole flickered
/// at every repaint while the user read its history. Each pane's wake waits here until main has heard of its clear,
/// or for `cap` at most, so a stalled main, or one that never answers, can't keep a pane from drawing. Only the
/// cleared pane waits: other panes' wakes and the changes that reach main go on as before.
///
/// Runs on the controller's writer queue.
struct TmuxClearWakeHolds {
    /// The longest a pane's wake is withheld for its clear.
    static let cap: Duration = .milliseconds(150)

    private struct Hold {
        let generation: UInt64
        let since: ContinuousClock.Instant
        var wakeWithheld = false
        /// Clears found that main hasn't heard of yet. Main hears them in the order they were found, one hop each.
        var unheard = 1
    }

    private var holds: [TmuxPaneID: Hold] = [:]
    private var generation: UInt64 = 0

    /// A clear was found in `paneID`'s output, before that output is fed: its wakes wait from `now`. The generation
    /// names a new hold, for its cap's release (`release(_:generation:at:)`); nil when the clear joins a hold already
    /// up, whose cap, counted from its first clear, still stands, so clears in a row can't hold a pane past `cap`.
    mutating func begin(_ paneID: TmuxPaneID, at now: ContinuousClock.Instant) -> UInt64? {
        if holds[paneID] != nil {
            holds[paneID]?.unheard += 1
            return nil
        }
        generation &+= 1
        holds[paneID] = Hold(generation: generation, since: now)
        return generation
    }

    /// Whether `paneID`'s renderer wake waits now; one that does runs at its release.
    mutating func withholds(_ paneID: TmuxPaneID) -> Bool {
        guard holds[paneID] != nil else { return false }
        holds[paneID]?.wakeWithheld = true
        return true
    }

    /// Main heard of one of `paneID`'s clears. The hold ends once it has heard of every clear found: a second clear
    /// found before main heard of the first keeps the pane's wakes waiting for its own word. Nil while it holds, or
    /// with no hold; otherwise whether a wake waited, to run now, and how long the hold lasted.
    mutating func heard(_ paneID: TmuxPaneID, at now: ContinuousClock.Instant) -> (wake: Bool, heldFor: Duration)? {
        guard var hold = holds[paneID] else { return nil }
        hold.unheard -= 1
        guard hold.unheard <= 0 else {
            holds[paneID] = hold
            return nil
        }
        return release(paneID, at: now)
    }

    /// Ends `paneID`'s hold, or, given its `generation`, the hold the cap was set for. Nil when there is no such
    /// hold (it ended already, or a newer clear began another); otherwise whether a wake waited, to run now, and
    /// how long the hold lasted, from its first clear.
    mutating func release(
        _ paneID: TmuxPaneID,
        generation: UInt64? = nil,
        at now: ContinuousClock.Instant
    ) -> (wake: Bool, heldFor: Duration)? {
        guard let hold = holds[paneID], generation.map({ $0 == hold.generation }) ?? true else { return nil }
        holds.removeValue(forKey: paneID)
        return (hold.wakeWithheld, now - hold.since)
    }

    /// The pane is gone: nothing waits for it, and its cap's release finds no hold.
    mutating func forget(_ paneID: TmuxPaneID) {
        holds.removeValue(forKey: paneID)
    }

    /// The session ended: nothing waits, and no cap's release finds a hold.
    mutating func removeAll() {
        holds.removeAll()
    }

    var isEmpty: Bool { holds.isEmpty }
}
