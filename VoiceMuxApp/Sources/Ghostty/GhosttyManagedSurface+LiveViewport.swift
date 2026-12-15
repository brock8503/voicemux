import Foundation

extension GhosttyManagedSurface {
    /// Whether Ghostty's own viewport, read now rather than from the state main last cached, is above its bottom. A
    /// rest in the grid has no pin while it is at the bottom, so above it Ghostty has stopped it at the follow limit
    /// since main last read: a frame main hears of late (drawn before that) mustn't pin the rest from its own bottom,
    /// which would move the viewport off the place it stopped at; the frame drawn at the limit takes the place instead.
    var liveViewportLeftItsBottom: Bool {
        let live = controlSurface.interactionState().scrollState
        return live.offset < live.maxRow
    }
}
