import Foundation

/// The active panes scrolled up over a clear whose renderer wakes wait on main for their place to be back
/// (`TmuxTerminalSession.handlePaneCleared`), until main tells the controller it heard of the clear
/// (`TmuxSessionController.clearHeard`).
///
/// The place is back at the pane's next change on main, which puts it back (`GhosttyManagedSurface.terminalDidChange`),
/// or at a viewport tell after the clearing output is fed: under a finger or a coast the scroll view tells the place
/// again at once, long before the reprint's change, and waiting for that change stopped a coast drawing for up to
/// `TmuxClearWakeHolds.cap`. Main hears of a clear before the writer feeds it, and the feed moves the viewport to the
/// bottom, undoing a tell made in between: only a tell after the feed's own hop to main counts.
struct TmuxClearWakeTells {
    /// Each waiting pane, and whether its clearing output is fed.
    private var waiting: [TmuxPaneID: Bool] = [:]

    /// `paneID` cleared scrolled up with no frame held: its wake waits for the place.
    mutating func wait(_ paneID: TmuxPaneID) {
        waiting[paneID] = false
    }

    /// The output that cleared `paneID` is fed: a tell from now on stays.
    mutating func fed(_ paneID: TmuxPaneID) {
        if waiting[paneID] != nil { waiting[paneID] = true }
    }

    /// The pane's viewport was told a place. True when that ends its wait: its clear is fed.
    mutating func told(_ paneID: TmuxPaneID) -> Bool {
        guard waiting[paneID] == true else { return false }
        waiting.removeValue(forKey: paneID)
        return true
    }

    /// Whether `paneID`'s wake waits for its place.
    func waits(_ paneID: TmuxPaneID) -> Bool {
        waiting[paneID] != nil
    }

    /// The pane changed on main, which puts its place back. True when that ends a wait.
    @discardableResult
    mutating func changed(_ paneID: TmuxPaneID) -> Bool {
        waiting.removeValue(forKey: paneID) != nil
    }

    mutating func forget(_ paneID: TmuxPaneID) {
        waiting.removeValue(forKey: paneID)
    }

    mutating func keep(only paneIDs: Set<TmuxPaneID>) {
        waiting = waiting.filter { paneIDs.contains($0.key) }
    }

    mutating func removeAll() {
        waiting.removeAll()
    }
}
