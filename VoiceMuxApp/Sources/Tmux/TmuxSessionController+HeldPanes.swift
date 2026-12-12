import Foundation

extension TmuxSessionController {
    /// Main says whether `paneID` holds a redraw over its frame now (`GhosttyManagedSurface`'s redraw hold). Only the
    /// active pane's changes reach main otherwise (`paneTerminalChanged`), and a hold counts its pane's output from
    /// them, so a hold over a split's other pane saw none of its reprint and ended `no_output` while the reprint
    /// showed (L528's unzoom). While it holds, the pane's changes reach main too, through the same coalescer; a pane
    /// that holds none sends nothing new however much it streams.
    func notePaneHoldsRedraw(_ paneID: TmuxPaneID, _ holds: Bool) {
        queue.async { [self] in paneChangeCoalescer.setHoldsRedraw(paneID, holds) }
    }
}
