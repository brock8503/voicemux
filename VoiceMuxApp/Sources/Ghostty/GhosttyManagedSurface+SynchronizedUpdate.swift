import Foundation

extension GhosttyManagedSurface {
    /// The pane's program opened a synchronized update (DEC mode 2026), or it closed (its end, the timeout or a clear
    /// hold's release), as the controller saw it. While it is open the pane is laid out by none of its output and no
    /// hold ends (`GhosttyRedrawSettle.updateOpenedAt`): a repaint that clears the history before its rows refill it,
    /// split across chunks, would show the pane's rows shifted, or drop its place to the bottom, in between. At the
    /// close the changes inside it are read at once, as one.
    func noteSynchronizedUpdate(open: Bool) {
        if open {
            redrawSettle.noteUpdateOpened(at: .now)
        } else if redrawSettle.closeUpdate() {
            terminalDidChange()
        }
        scheduleRedrawSettle()
    }
}
