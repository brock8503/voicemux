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
}

private final class ObservedChange: @unchecked Sendable {
    var fired = false
}
