import CoreGraphics

/// Where the window's top was in a pane's surface, from the surface's top, while the pane was scrolled up (nil at
/// the bottom), for each of the surface's last few sizes: the rows a scrolled-up pane showed, which its held picture
/// shows through a turn (`GhosttyPaneScrollContainerView.resizedHeldPlacement`). Kept by size, so the turned size's
/// layouts don't overwrite the picture's.
struct GhosttyScrolledWindowTops {
    private(set) var tops: [(size: CGSize, top: CGFloat?)] = []

    /// Notes where the window's top is in a surface `size` big: `top` from its top while scrolled up, else nil.
    mutating func remember(_ top: CGFloat?, surfaceSize size: CGSize) {
        let top = top.flatMap { $0.isFinite ? $0 : nil }
        if let last = tops.last, last.size == size, last.top == top { return }
        tops.removeAll { $0.size == size }
        tops.append((size, top))
        if tops.count > 4 { tops.removeFirst() }
    }

    /// The window's top last noted for a scrolled-up surface `size` big (within half a point), if any.
    func top(surfaceSize size: CGSize) -> CGFloat? {
        tops.last { abs($0.size.width - size.width) <= 0.5 && abs($0.size.height - size.height) <= 0.5 }?.top
    }
}

extension GhosttyPaneScrollContainerView {
    /// A resize's held picture over the pane's window, `window` big: its last used row's bottom at `rowsBottom`, where
    /// the live surface puts the pane's last row (the window's followed bottom, above the slide's lift), as the reprint
    /// will, so no row moves when the hold lets go. A pane with no history above its screen keeps its first row at
    /// the top instead, as its rows don't reach the bottom. The rest of the window is the terminal's background, not
    /// a cropped picture of the tall grid's history above the rows. A pane scrolled up shows the rows it showed:
    /// the picture's `scrolledWindowTop` (from its top) at the window's top, the held place's first row, which the
    /// live surface puts back there; by its last row, a portrait picture showed rows 44 lines below the place.
    nonisolated static func resizedHeldPlacement(
        picture: CGSize, usedBottom: CGFloat?, hasHistory: Bool, window: CGSize, rowsBottom: CGFloat,
        scrolledWindowTop: CGFloat? = nil
    ) -> GhosttyHeldPicturePlacement {
        let bottom = min(usedBottom.flatMap { $0.isFinite ? $0 : nil } ?? picture.height, picture.height)
        let target = rowsBottom.isFinite ? min(max(rowsBottom, 0), window.height) : window.height
        let byRows = hasHistory ? target - bottom : min(target - bottom, 0)
        let top = scrolledWindowTop.map { -min(max($0, 0), picture.height) } ?? byRows
        return GhosttyHeldPicturePlacement(
            view: CGRect(origin: .zero, size: window),
            picture: CGRect(origin: CGPoint(x: 0, y: top), size: picture)
        )
    }
}
