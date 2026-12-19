import Foundation

extension TmuxTerminalSession {
    /// `paneID`'s viewport was told a place on main. A pane whose renderer wake waits for its place after a fed clear
    /// (`TmuxClearWakeTells`) has it back: its renderer may draw.
    func handleViewportTold(_ paneID: TmuxPaneID) {
        guard clearWakeTells.told(paneID) else { return }
        VoiceMuxLog.debug(.terminal, "pane.clearWakeTold", ["pane": paneID.rawValue])
        controller?.clearHeard(paneID)
    }
}
