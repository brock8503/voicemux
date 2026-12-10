import CoreGraphics

extension GhosttyPaneScrollGeometry {
    /// The part of a pane's top under the top bars that its slide keeps the cursor's row below (`GhosttyPaneSlide`):
    /// `hiddenTop`, except in landscape when not one row of `cellHeight` fits between the bars' foot and the
    /// `cover` over the pane's `visibleHeight`, as with the composer's spelling row up over the keyboard. There
    /// the slide may go on under the bars, so the cursor's row still shows above the cover, with the rows over it
    /// under the title. All in the same points.
    static func slideHiddenTop(
        hiddenTop: CGFloat, visibleHeight: CGFloat, cover: CGFloat, cellHeight: CGFloat, isLandscape: Bool
    ) -> CGFloat {
        guard isLandscape, cover > 0, cellHeight > 0 else { return hiddenTop }
        let room = visibleHeight - cover - hiddenTop
        return room < cellHeight * (1 - slideRowTolerance) ? 0 : hiddenTop
    }
}
