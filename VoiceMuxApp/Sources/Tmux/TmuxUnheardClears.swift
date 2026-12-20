import Foundation

/// The panes a chunk being fed clears, counted from before the feed until main has run what the feed sent. The
/// controller feeds off main, so a clear empties a pane's history before main hears of it; main reads this directly
/// to end nothing on that half-drawn state (`GhosttyManagedSurface.isClearUnheard`).
final class TmuxUnheardClears: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [TmuxPaneID: Int] = [:]

    func contains(_ paneID: TmuxPaneID) -> Bool {
        lock.withLock { counts[paneID] != nil }
    }

    /// `panes` are cleared by the chunk about to be fed.
    func add(_ panes: [TmuxPaneID]) {
        lock.withLock { for pane in panes { counts[pane, default: 0] += 1 } }
    }

    /// Main has run what the feed of a chunk clearing `panes` sent, or the chunk was held back unfed.
    func remove(_ panes: [TmuxPaneID]) {
        lock.withLock {
            for pane in panes {
                guard let count = counts[pane] else { continue }
                counts[pane] = count > 1 ? count - 1 : nil
            }
        }
    }
}

extension TmuxSessionController {
    /// Whether `paneID`'s clear is fed, or being fed, and main is yet to run what the feed sent. Safe from any thread.
    func isClearUnheard(_ paneID: TmuxPaneID) -> Bool {
        unheardClears.contains(paneID)
    }

    /// On main, once what the feed of a chunk clearing `panes` sent has run (the update it opens included, which the
    /// feed sends): their clears are heard, and main checks again what it waited on.
    func catchUpClears(_ panes: [TmuxPaneID]) {
        unheardClears.remove(panes)
        callbacks.onPaneClearsCaughtUp(panes)
    }
}
