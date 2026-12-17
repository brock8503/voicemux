import UIKit

// A full-screen program's rows: tmux gives it the rows above the toolbar's keys (`TmuxClientSizePolicy.altRows`), but
// it draws its first frames at the rows the shell had, the tall grid's, until that size reaches it. The pane shows
// only the program's rows from its first frame on, so the rest never shows running on under the toolbar and then goes.
extension GhosttyPaneScrollContainerView {
    /// Where a full-screen program's rows end, in the pane's points: `rows` rows of `cellHeight` below tmux's first
    /// row, which sits at `firstRowY`. Nil, showing the whole pane, without the rows or a row height, or when that
    /// is at or past `paneBottom`.
    nonisolated static func alternateScreenFloor(
        firstRowY: CGFloat, rows: UInt32?, cellHeight: CGFloat, paneBottom: CGFloat
    ) -> CGFloat? {
        guard let rows, rows > 0, cellHeight.isFinite, cellHeight > 0, firstRowY.isFinite, paneBottom.isFinite
        else { return nil }
        let floor = firstRowY + CGFloat(rows) * cellHeight
        return floor < paneBottom ? floor : nil
    }

    /// Cuts the pane off below a full-screen program's rows while it shows the program's screen
    /// (`showsAlternateScreen`), the held frame of a resize with it; otherwise shows it whole. tmux's first row is
    /// the grid's shift below the terminal's top edge (`TerminalTopOverscan`), as the policy counts the rows from.
    /// A pane fitted at a scale (a wider client owns the window) has the client's rows, and shows them whole. Asked
    /// with each frame on screen, the frame a program goes to or leaves its alternate screen with among them.
    func clipToAlternateScreenRows() {
        guard let floor = attachedSurface.flatMap({ alternateScreenFloor(for: $0) }) else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let mask = layer.mask ?? CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.backgroundColor = UIColor.black.cgColor
        mask.frame = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(floor - bounds.minY, 0))
        CATransaction.commit()
        if layer.mask !== mask { layer.mask = mask }
    }

    /// Where `surface`'s full-screen program's rows end in the pane, where `clipToAlternateScreenRows` cuts it off;
    /// nil while the pane shows whole.
    func alternateScreenFloor(for surface: GhosttyManagedSurface) -> CGFloat? {
        guard transform.isIdentity, window != nil, showsAlternateScreen(surface) else { return nil }
        let cellHeight = cellHeight(for: surface)
        let shift = TerminalTopOverscan.gridShift(cellHeight: cellHeight, scale: traitCollection.displayScale)
        let firstRowY = convert(CGPoint(x: 0, y: TerminalTopOverscan.points + shift), from: nil).y
        return Self.alternateScreenFloor(
            firstRowY: firstRowY, rows: surface.alternateScreenRows, cellHeight: cellHeight, paneBottom: bounds.maxY
        )
    }
}
