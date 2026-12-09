import Observation
@testable import VoiceMux
import XCTest

@MainActor
final class GhosttyTerminalHorizontalPanTests: XCTestCase {
    func testPanningClampsToTheRange() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -500)
        XCTAssertEqual(pan.offset, 400)
        pan.pan(by: 600)
        XCTAssertEqual(pan.offset, 0)
    }

    func testAFingerMovingRightMovesTheOffsetLeft() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -300)
        pan.pan(by: 100)
        XCTAssertEqual(pan.offset, 200)
    }

    func testShrinkingTheRangeClampsTheOffset() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -300)
        pan.setRange(maxOffset: 100)
        XCTAssertEqual(pan.offset, 100)
        pan.setRange(maxOffset: 0)
        XCTAssertEqual(pan.offset, 0)
    }

    func testAnInvalidRangeIsNothingToPan() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.setRange(maxOffset: -5)
        XCTAssertEqual(pan.maxOffset, 0)
        pan.setRange(maxOffset: .infinity)
        XCTAssertEqual(pan.maxOffset, 0)
        pan.setRange(maxOffset: .nan)
        XCTAssertEqual(pan.maxOffset, 0)
    }

    /// A movement that isn't a number, as a broken touch might give, leaves the offset where it is.
    func testPanningByANonFiniteDeltaLeavesTheOffset() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -100)
        pan.pan(by: .nan)
        pan.pan(by: .infinity)
        pan.pan(by: -.infinity)
        XCTAssertEqual(pan.offset, 100)
    }

    func testResetReturnsToTheLeftEdge() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -250)
        pan.reset()
        XCTAssertEqual(pan.offset, 0)
    }

    func testShowingTheCursorPansTheLeast() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 600)
        pan.show(cursorMinX: 500, cursorMaxX: 509, viewWidth: 390)
        XCTAssertEqual(pan.offset, 119)
        pan.pan(by: 1000)
        pan.pan(by: -300)
        pan.show(cursorMinX: 100, cursorMaxX: 109, viewWidth: 390)
        XCTAssertEqual(pan.offset, 100)
        pan.show(cursorMinX: 150, cursorMaxX: 159, viewWidth: 390)
        XCTAssertEqual(pan.offset, 100)
    }

    func testShowingACursorWiderThanTheViewShowsItsLeadingEdge() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 600)
        pan.show(cursorMinX: 200, cursorMaxX: 700, viewWidth: 390)
        XCTAssertEqual(pan.offset, 200)
    }

    func testShowingTheCursorStaysInTheRange() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 100)
        pan.show(cursorMinX: 500, cursorMaxX: 509, viewWidth: 390)
        XCTAssertEqual(pan.offset, 100)
    }

    func testFollowingEndsAfterTheSpanOrAPan() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        XCTAssertFalse(pan.followsCursor(at: 10))
        pan.noteInput(at: 10)
        XCTAssertTrue(pan.followsCursor(at: 10))
        XCTAssertTrue(pan.followsCursor(at: 10 + GhosttyTerminalHorizontalPan.followSpan - 0.01))
        XCTAssertFalse(pan.followsCursor(at: 10 + GhosttyTerminalHorizontalPan.followSpan + 0.01))
        pan.noteInput(at: 20)
        pan.pan(by: -10)
        XCTAssertFalse(pan.followsCursor(at: 20))
    }

    func testShownFraction() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 390)
        pan.pan(by: -195)
        XCTAssertEqual(pan.shownFraction(viewWidth: 390), 0.25...0.75)
    }

    func testShownFractionWithNothingToPanIsTheWhole() {
        let pan = GhosttyTerminalHorizontalPan()
        XCTAssertEqual(pan.shownFraction(viewWidth: 390), 0...1)
    }

    func testShownFractionWithAnInvalidWidthIsAValidRange() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 390)
        pan.pan(by: -195)
        for width: CGFloat in [-100, .nan, .infinity] {
            let fraction = pan.shownFraction(viewWidth: width)
            XCTAssertEqual(fraction, 0.5...0.5)
        }
    }

    func testShowingAnUnplaceableCursorLeavesTheOffset() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 600)
        pan.show(cursorMinX: 500, cursorMaxX: 509, viewWidth: 390)
        pan.show(cursorMinX: .nan, cursorMaxX: 509, viewWidth: 390)
        pan.show(cursorMinX: 0, cursorMaxX: .infinity, viewWidth: 390)
        pan.show(cursorMinX: 0, cursorMaxX: 9, viewWidth: .nan)
        XCTAssertEqual(pan.offset, 119)
    }

    /// Setting the range it has, or resetting at the left edge, changes nothing a layout watches, so it doesn't
    /// lay the panes out again.
    func testAnUnchangedRangeOrResetTellsNoObserver() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        let changed = ObservedChange()
        withObservationTracking { _ = (pan.offset, pan.maxOffset) } onChange: { changed.fired = true }
        pan.setRange(maxOffset: 400)
        pan.reset()
        XCTAssertFalse(changed.fired)
        pan.setRange(maxOffset: 300)
        XCTAssertTrue(changed.fired)
    }

    /// A drag moves the window with the finger one to one, and past an end by the rubber band, less than the
    /// finger; lifted there, the window springs back to the end.
    func testADragPastAnEndRubberBandsAndSpringsBack() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -100, at: 9.9)
        XCTAssertEqual(pan.offset, 100)
        pan.drag(by: 160, at: 9.95)
        XCTAssertLessThan(pan.offset, 0)
        XCTAssertGreaterThan(pan.offset, -60)
        XCTAssertEqual(pan.offset, -GhosttyHorizontalPanMomentum.rubberBand(60, dimension: 390), accuracy: 0.001)

        pan.endDrag(velocity: 0, at: 10)
        XCTAssertTrue(pan.isMoving)
        pan.advance(to: 10.1)
        XCTAssertLessThan(pan.offset, 0)
        XCTAssertGreaterThan(pan.offset, -GhosttyHorizontalPanMomentum.rubberBand(60, dimension: 390))
        pan.advance(to: 13)
        XCTAssertFalse(pan.isMoving)
        XCTAssertEqual(pan.offset, 0)
    }

    /// A flick glides the window on after the finger lifts and rests within the range; a touch stops it where it
    /// is.
    func testAFlickGlidesOnAndATouchStopsIt() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 1200)
        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -50, at: 0)
        pan.endDrag(velocity: -1500, at: 0.01)
        pan.advance(to: 0.2)
        let gliding = pan.offset
        XCTAssertGreaterThan(gliding, 50 + 100)
        pan.catchMomentum()
        XCTAssertFalse(pan.isMoving)
        pan.advance(to: 1)
        XCTAssertEqual(pan.offset, gliding)

        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -1, at: 2)
        pan.endDrag(velocity: -1500, at: 2)
        pan.advance(to: 7)
        XCTAssertFalse(pan.isMoving)
        XCTAssertGreaterThan(pan.offset, gliding)
        XCTAssertLessThanOrEqual(pan.offset, 1200)
    }

    /// Typing that follows the cursor, a reset, or a new range stops a glide.
    func testTheCursorAResetOrANewRangeStopsAGlide() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 1200)
        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -1, at: 0)
        pan.endDrag(velocity: -1500, at: 0)
        XCTAssertTrue(pan.isMoving)
        pan.show(cursorMinX: 10, cursorMaxX: 19, viewWidth: 390)
        XCTAssertFalse(pan.isMoving)

        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -1, at: 0)
        pan.endDrag(velocity: -1500, at: 0)
        pan.reset()
        XCTAssertFalse(pan.isMoving)
        XCTAssertEqual(pan.offset, 0)

        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -1, at: 0)
        pan.endDrag(velocity: -1500, at: 0)
        pan.advance(to: 0.3)
        pan.setRange(maxOffset: 100)
        XCTAssertFalse(pan.isMoving)
        XCTAssertLessThanOrEqual(pan.offset, 100)
    }

    /// A finger held still before it lifts throws nothing, though the pan's velocity still has its last movement:
    /// the window stays where the finger left it.
    func testAFingerHeldStillBeforeLiftingThrowsNothing() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 1200)
        pan.beginDrag(viewWidth: 390)
        pan.drag(by: -100, at: 1)
        pan.endDrag(velocity: -1500, at: 1 + GhosttyTerminalHorizontalPan.stillLift)
        XCTAssertFalse(pan.isMoving)
        XCTAssertEqual(pan.offset, 100)
    }

    /// Lifting a finger with no drag under way leaves the window be.
    func testEndingWithoutADragDoesNothing() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 400)
        pan.pan(by: -100)
        pan.endDrag(velocity: -2000, at: 0)
        XCTAssertFalse(pan.isMoving)
        XCTAssertEqual(pan.offset, 100)
    }
}

private final class ObservedChange: @unchecked Sendable {
    var fired = false
}
