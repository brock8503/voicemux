import CoreGraphics
import Foundation
import Observation
import QuartzCore

/// Where the wide terminal's window sits sideways on its canvas, which is the screen's width times the
/// terminal width setting. The offset is in canvas points from the canvas's left edge.
@MainActor
@Observable
final class GhosttyTerminalHorizontalPan {
    /// How long after typing the window keeps following the cursor, unless a pan ends it sooner.
    static let followSpan: TimeInterval = 1.0
    /// A finger held still this long before it lifts throws nothing: the pan's velocity keeps the last movement's
    /// however long the finger rests, so a scroll view's content stays put then too.
    static let stillLift: TimeInterval = 0.1

    /// Within `0...maxOffset` at rest; past an end by the rubber band while a drag or a glide runs past it.
    private(set) var offset: CGFloat = 0
    /// How far the window can pan, the canvas's width less the view's. Zero when the canvas fits.
    private(set) var maxOffset: CGFloat = 0
    @ObservationIgnored private var followsCursorUntil: TimeInterval = -.infinity
    /// Where the finger would have the window during a drag, past an end by as much as the finger is; the window
    /// shows it rubber-banded (`GhosttyHorizontalPanMomentum.rubberBand`). Nil while no drag is under way.
    @ObservationIgnored private var dragOffset: CGFloat?
    /// When the finger last moved during the drag.
    @ObservationIgnored private var lastDragMove: TimeInterval = -.infinity
    /// The view's width, which the rubber band past an end is measured against.
    @ObservationIgnored private var viewWidth: CGFloat = 0
    /// The glide after a drag, and when the finger lifted; nil at rest.
    @ObservationIgnored private var momentum: (motion: GhosttyHorizontalPanMomentum, start: TimeInterval)?
    @ObservationIgnored private var displayLink: CADisplayLink?

    /// Whether the window is gliding or springing back after a drag.
    var isMoving: Bool { momentum != nil }
    /// Whether a drag is under way (`beginDrag` to `endDrag`).
    var isDragging: Bool { dragOffset != nil }

    /// Sets how far the window can pan. A negative or non-finite range is nothing to pan.
    /// Each value is written only when it changes, so a layout that sets the same range lays nothing out again.
    func setRange(maxOffset newMaxOffset: CGFloat) {
        let range = newMaxOffset.isFinite ? max(0, newMaxOffset) : 0
        if maxOffset != range {
            maxOffset = range
            stopMomentum()
            dragOffset = nil
        }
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
        stopMomentum()
        dragOffset = nil
        if offset != 0 { offset = 0 }
    }

    /// A finger touched down: the window stops where it is, as a scroll view's content does, and a window past an
    /// end goes back to it.
    func catchMomentum() {
        guard momentum != nil else { return }
        stopMomentum()
        let clampedOffset = clamped(offset)
        if offset != clampedOffset { offset = clampedOffset }
    }

    /// A sideways drag starts, in a view `viewWidth` wide: the window stops any glide, and follows the finger
    /// from where it shows.
    func beginDrag(viewWidth: CGFloat) {
        stopMomentum()
        lastDragMove = -.infinity
        followsCursorUntil = -.infinity
        self.viewWidth = viewWidth.isFinite ? max(0, viewWidth) : 0
        let edge = clamped(offset)
        dragOffset = edge + GhosttyHorizontalPanMomentum.fingerOvershoot(offset - edge, dimension: self.viewWidth)
    }

    /// The finger moved `delta` during a drag: the window moves with it one to one, and past an end by the rubber
    /// band, at `time`. Without `beginDrag` it pans as `pan(by:)`.
    func drag(by delta: CGFloat, at time: TimeInterval) {
        guard delta.isFinite else { return }
        guard let dragOffset else {
            pan(by: delta)
            return
        }
        if delta != 0 { lastDragMove = time }
        let finger = dragOffset - delta
        self.dragOffset = finger
        let edge = clamped(finger)
        let shown = edge + GhosttyHorizontalPanMomentum.rubberBand(finger - edge, dimension: viewWidth)
        if offset != shown { offset = shown }
    }

    /// The finger lifted at `time`, moving at `velocity` points a second (a finger moving left is negative): the
    /// window glides on and slows, or springs back from past an end (`GhosttyHorizontalPanMomentum`). A finger
    /// that rested `stillLift` or longer before lifting throws nothing.
    func endDrag(velocity: CGFloat, at time: TimeInterval) {
        guard dragOffset != nil else { return }
        dragOffset = nil
        let thrown = velocity.isFinite && time - lastDragMove < Self.stillLift ? -velocity : 0
        let motion = GhosttyHorizontalPanMomentum(offset: offset, velocity: thrown, maxOffset: maxOffset)
        guard !motion.isFinished(at: 0) else {
            settle(at: motion.restingOffset)
            return
        }
        momentum = (motion, time)
        startDisplayLink()
    }

    /// Moves the window to where its glide has it at `time`, and ends the glide once it rests. The display link
    /// calls this each frame; a test can call it with times of its own.
    func advance(to time: TimeInterval) {
        guard let (motion, start) = momentum else { return }
        let elapsed = time - start
        if motion.isFinished(at: elapsed) {
            stopMomentum()
            settle(at: motion.restingOffset)
            return
        }
        let next = motion.offset(at: elapsed)
        if offset != next { offset = next }
    }

    /// Pans the least that puts the cursor's span, in canvas points, inside the view. A span wider than
    /// the view shows its leading edge. A call with a value that isn't finite leaves the offset be.
    func show(cursorMinX: CGFloat, cursorMaxX: CGFloat, viewWidth: CGFloat) {
        guard cursorMinX.isFinite, cursorMaxX.isFinite, viewWidth.isFinite else { return }
        catchMomentum()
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

    private func settle(at resting: CGFloat) {
        let rest = clamped(resting)
        if offset != rest { offset = rest }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: GhosttyHorizontalPanFrameTarget(pan: self), selector: #selector(GhosttyHorizontalPanFrameTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopMomentum() {
        momentum = nil
        displayLink?.invalidate()
        displayLink = nil
    }
}

/// The display link's target: it holds the pan weakly, so a pan that goes away ends its glide.
private final class GhosttyHorizontalPanFrameTarget: NSObject {
    private weak var pan: GhosttyTerminalHorizontalPan?

    init(pan: GhosttyTerminalHorizontalPan) {
        self.pan = pan
    }

    @MainActor @objc func step(_ link: CADisplayLink) {
        guard let pan else {
            link.invalidate()
            return
        }
        pan.advance(to: link.targetTimestamp)
    }
}
