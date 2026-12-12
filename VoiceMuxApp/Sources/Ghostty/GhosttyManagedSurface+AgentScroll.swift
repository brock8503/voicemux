import UIKit

// The agent's `scroll_terminal`: the viewport moved as the user's own scroll would move it, by the path a reconnect
// uses to put a place back (`restore(_:)`), so the tall grid and its pins stay right.
extension GhosttyManagedSurface {
    /// How far the viewport sits above the pane's followed bottom, in rows; 0 at it.
    var rowsAboveBottomForAgent: UInt64 {
        if case .rowsAboveBottom(let rows, _) = keptScrollPosition { return rows }
        return 0
    }

    /// How many rows of the pane the user sees: the part of its view inside the window, in cells. Nil off screen.
    var shownRowsForAgent: Int? {
        guard let window = view.window else { return nil }
        let size = controlSurface.currentSize()
        let shown = view.convert(view.bounds, to: window).intersection(window.bounds)
        guard !shown.isNull else { return nil }
        return AgentScroll.shownRows(
            visibleHeight: shown.height, cellHeight: Double(size.cell_height_px) / max(window.screen.scale, 1)
        )
    }

    /// Whether the pane's scrolling moves its own viewport: false for a full-screen app on the alternate screen, or
    /// one that reads the mouse, which keys would scroll instead.
    var scrollsItsViewport: Bool {
        refreshInteractionState()
        return scrollRoute == .viewport
    }

    /// Moves the viewport to `rows` above the followed bottom, stopping a fling still in flight first and letting go
    /// of a held place as a user's scroll does; 0 returns to the bottom. False, and nothing moves, when the pane's
    /// scrolling doesn't move its viewport.
    @discardableResult
    func scrollViewport(toRowsAboveBottom rows: UInt64) -> Bool {
        guard scrollsItsViewport else { return false }
        guard rows > 0 else {
            scrollViewportToBottom()
            return true
        }
        // The scroll container's stopViewportScroll: a fling still in flight stops here.
        onScrollToBottom?()
        releaseHeldAnchor()
        settlePinForDrag()
        restore(.rowsAboveBottom(rows, cellOffset: 0))
        return true
    }
}
