import UIKit

/// The finger's place as the terminal puts a kept place back (`GhosttyKeptPlace`): the rows have new numbers, so
/// the scroll view's offset, which counts rows from the history's top, moves to the same rows in the new numbers,
/// with whatever the finger moved since the terminal was last told.
struct GhosttyPlaceRebase: Equatable {
    /// The position the terminal was last asked for, in the rows' numbers before the place was put back; nil when
    /// none was sent.
    let sent: GhosttyPaneScrollPosition?
    /// The scroll view's offset as the restored scroll state was read.
    let contentOffsetY: CGFloat
    let cellHeight: CGFloat

    /// The offset that shows `restored`, where the terminal put the place it was last asked for, moved on by what
    /// the offset is past that place: a finger's move not yet sent, a bounce past the top, a pin's lift.
    func contentOffsetY(
        restored: GhosttySurfaceScrollState, maxContentOffsetY: CGFloat, gridTravel: CGFloat
    ) -> CGFloat {
        let place = GhosttyPaneScrollGeometry.contentOffsetY(
            for: restored, cellHeight: cellHeight, maxContentOffsetY: maxContentOffsetY, gridTravel: gridTravel
        )
        guard let sent, cellHeight.isFinite, cellHeight > 0, contentOffsetY.isFinite else { return place }
        return place + contentOffsetY - (CGFloat(sent.row) + CGFloat(sent.cellOffset)) * cellHeight
    }
}

/// Under a finger or a coast the scroll view's offset is the place, and the terminal's viewport is set from it. The
/// terminal keeps that place across an erase of the history by itself; this is where the offset follows it.
extension GhosttyPaneScrollContainerView {
    /// The scroll state the document is laid out from: the terminal's, or mid-drag the frame on screen's while it
    /// shows the bottom (`GhosttyPaneScrollGeometry.dragState`).
    func documentState(of surface: GhosttyManagedSurface) -> GhosttySurfaceScrollState {
        guard isActiveViewportScrollInteraction else { return surface.scrollState }
        return GhosttyPaneScrollGeometry.dragState(
            live: surface.scrollState, shownFrame: surface.shownFrameScrollState, laidOut: laidOutDocumentState
        )
    }

    /// The finger's place before the document is laid out from a restored scroll state.
    func placeRebase(of surface: GhosttyManagedSurface) -> GhosttyPlaceRebase {
        GhosttyPlaceRebase(
            sent: lastSentViewportScrollPosition, contentOffsetY: scrollView.contentOffset.y,
            cellHeight: cellHeight(for: surface)
        )
    }

    /// Lays the document out at `contentSize`, from the restored scroll state, and moves the offset onto the
    /// restored place in it. Both in one programmatic step: a document that shrank under the offset would have the
    /// scroll view pull the offset in by itself, and that isn't the finger asking for another row. Only the offset
    /// is set: `setContentOffset(_:animated:)` would end a coast.
    func apply(_ rebase: GhosttyPlaceRebase, to surface: GhosttyManagedSurface, contentSize: CGSize) {
        let state = surface.scrollState
        let offsetY = rebase.contentOffsetY(
            restored: state, maxContentOffsetY: max(0, contentSize.height - max(scrollWindowHeight, 1)),
            gridTravel: gridTravel(for: surface) ?? 0
        )
        let moved = offsetY - scrollView.contentOffset.y
        withProgrammaticScrollSynchronization {
            synchronizeContentSize(contentSize)
            scrollView.contentOffset.y = offsetY
        }
        lastSentViewportScrollPosition = GhosttyPaneScrollGeometry.position(for: state)
        VoiceMuxLog.debug(.terminal, "pane.rebased", [
            "rows": rebase.cellHeight > 0 ? String(format: "%.1f", moved / rebase.cellHeight) : "none",
            "total": Int(state.total), "coasting": scrollView.isDecelerating
        ])
    }
}
