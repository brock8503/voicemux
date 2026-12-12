import Foundation

extension TmuxTerminalSession {
    /// Tells the controller whether `paneID` holds a redraw now, when that changed: only the active pane's changes
    /// reach main otherwise, and the hold counts the pane's output from them
    /// (`TmuxSessionController.notePaneHoldsRedraw`).
    /// Called after anything here that can start a hold over a pane (tmux's size, a clear, a render hold's timeout)
    /// and as a hold ends; a pane that goes away holds nothing.
    func syncRedrawHold(of paneID: TmuxPaneID) {
        let holds = surfacesByPaneID[paneID]?.renderer.isHoldingRedraw ?? false
        guard heldRedrawPaneIDs.contains(paneID) != holds else { return }
        if holds { heldRedrawPaneIDs.insert(paneID) } else { heldRedrawPaneIDs.remove(paneID) }
        controller?.notePaneHoldsRedraw(paneID, holds)
    }
}
