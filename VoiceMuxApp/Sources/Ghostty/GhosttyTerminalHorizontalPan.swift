import CoreGraphics
import Foundation
import Observation

/// Where the wide terminal's window sits sideways on its canvas, which is the screen's width times the
/// terminal width setting. The offset is in canvas points from the canvas's left edge.
@MainActor
@Observable
final class GhosttyTerminalHorizontalPan {
    /// How long after typing the window keeps following the cursor, unless a pan ends it sooner.
    static let followSpan: TimeInterval = 1.0

    private(set) var offset: CGFloat = 0
    /// How far the window can pan, the canvas's width less the view's. Zero when the canvas fits.
    private(set) var maxOffset: CGFloat = 0
    @ObservationIgnored private var followsCursorUntil: TimeInterval = -.infinity

    /// Sets how far the window can pan. A negative or non-finite range is nothing to pan.
    /// Each value is written only when it changes, so a layout that sets the same range lays nothing out again.
    func setRange(maxOffset newMaxOffset: CGFloat) {
        let range = newMaxOffset.isFinite ? max(0, newMaxOffset) : 0
        if maxOffset != range { maxOffset = range }
        let clampedOffset = clamped(offset)
        if offset != clampedOffset { offset = clampedOffset }
    }

    /// Pans by a finger's movement: a finger moving right shows more of the canvas's left. The user's pan
    /// ends the following of the cursor. A movement that isn't finite leaves the offset be.
    func pan(by delta: CGFloat) {
        guard delta.isFinite else { return }
        followsCursorUntil = -.infinity
        offset = clamped(offset - delta)
    }

    func reset() {
        if offset != 0 { offset = 0 }
    }

    /// Pans the least that puts the cursor's span, in canvas points, inside the view. A span wider than
    /// the view shows its leading edge. A call with a value that isn't finite leaves the offset be.
    func show(cursorMinX: CGFloat, cursorMaxX: CGFloat, viewWidth: CGFloat) {
        guard cursorMinX.isFinite, cursorMaxX.isFinite, viewWidth.isFinite else { return }
        if cursorMaxX - cursorMinX > viewWidth || cursorMinX < offset {
            offset = clamped(cursorMinX)
        } else if cursorMaxX > offset + viewWidth {
            offset = clamped(cursorMaxX - viewWidth)
        }
    }

    func noteInput(at time: TimeInterval) {
        followsCursorUntil = time + Self.followSpan
    }

    func followsCursor(at time: TimeInterval) -> Bool {
        time <= followsCursorUntil
    }

    /// The part of the canvas, from 0 to 1, the view shows, for the position bar.
    func shownFraction(viewWidth: CGFloat) -> ClosedRange<CGFloat> {
        let width = viewWidth.isFinite ? max(0, viewWidth) : 0
        let canvasWidth = maxOffset + width
        guard maxOffset > 0, canvasWidth > 0 else { return 0...1 }
        let lower = min(max(offset / canvasWidth, 0), 1)
        let upper = min(max((offset + width) / canvasWidth, lower), 1)
        return lower...upper
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), maxOffset)
    }
}
