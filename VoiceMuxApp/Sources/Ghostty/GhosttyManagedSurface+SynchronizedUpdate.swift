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

extension GhosttyManagedSurface {
    /// Main has run what the feed of the pane's clear sent: its state is whole again.
    func noteClearCaughtUp() { scheduleRedrawSettle() }
}

extension GhosttyManagedSurface {
    /// A cleared place whose rows didn't come back stands at its rows above the bottom, or, scrolled up further than
    /// the repaint's history reaches, at the history's top: the nearest place there is, not the bottom. It ends on a
    /// whole repaint (no hold ends on a half-drawn pane), unlike a reconnect's replay, whose place deeper than the
    /// history goes to the bottom to follow the replay until it fits (`GhosttyPaneGridScroll.place`).
    func restoreStandingInHistory(_ position: GhosttyKeptScrollPosition) {
        refreshInteractionState()
        guard case .rowsAboveBottom(let rows, _) = position else { return restore(position) }
        let deepest = gridScroll.travelRows + scrollState.maxRow
        restore(rows > deepest ? .rowsAboveBottom(deepest, cellOffset: 0) : position)
    }
}
