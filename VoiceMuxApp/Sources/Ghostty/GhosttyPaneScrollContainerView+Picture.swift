import UIKit

extension GhosttyPaneScrollContainerView {
    /// How much of a pane `pane` points high the screen shows, from its top: down to the cover's top (the keyboard
    /// and the composer), `cover` points up from the pane's bottom, and never past the scroll view's window, `window`
    /// points high, which with the tall screen ends at the screen's bottom edge while the pane runs on below it.
    nonisolated static func pictureHeight(pane: CGFloat, cover: CGFloat, window: CGFloat) -> CGFloat {
        min(max(pane - cover, 0), window)
    }

    /// The bottom of the part of this pane the screen shows (`pictureHeight`), in `view`'s points: the scroll view's
    /// window is `window` points high. At least a point below the pane's top.
    func pictureBottom(in view: UIView, window: CGFloat) -> CGFloat {
        let height = Self.pictureHeight(pane: bounds.height, cover: coverHeight, window: window)
        return convert(CGPoint(x: 0, y: max(height, 1)), to: view).y
    }
}
