import XCTest
@testable import VoiceMux

final class GhosttyScrollToBottomButtonTests: XCTestCase {
    private func state(total: UInt64, offset: UInt64, len: UInt64) -> GhosttySurfaceScrollState {
        GhosttySurfaceScrollState(total: total, offset: offset, len: len, cellOffset: 0)
    }

    func testHiddenAtTheBottom() {
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: state(total: 100, offset: 76, len: 24), route: .viewport, isSuppressed: false
        ))
    }

    func testShownWhileScrolledUp() {
        XCTAssertTrue(GhosttyScrollToBottomButton.isVisible(
            scrollState: state(total: 100, offset: 75, len: 24), route: .viewport, isSuppressed: false
        ))
        XCTAssertTrue(GhosttyScrollToBottomButton.isVisible(
            scrollState: state(total: 100, offset: 0, len: 24), route: .viewport, isSuppressed: false
        ))
    }

    func testHiddenWithoutHistory() {
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: state(total: 24, offset: 0, len: 24), route: .viewport, isSuppressed: false
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: .empty, route: .viewport, isSuppressed: false
        ))
    }

    func testHiddenWhenScrollingDoesNotMoveTheViewport() {
        let scrolledUp = state(total: 100, offset: 10, len: 24)
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: scrolledUp, route: .altScreenCursor, isSuppressed: false
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: scrolledUp, route: .mouseReport, isSuppressed: false
        ))
    }

    func testHiddenWhenSuppressed() {
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: state(total: 100, offset: 10, len: 24), route: .viewport, isSuppressed: true
        ))
    }

    /// With the tall screen, a rest in the grid's rows above the followed bottom shows the button, though Ghostty's
    /// viewport is at its own bottom; the alternate screen still hides it.
    func testShownForARestAboveTheFollowedBottomInTheTallGrid() {
        let atBottom = state(total: 100, offset: 76, len: 24)
        XCTAssertTrue(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .viewport, isSuppressed: false, gridRowsAboveBottom: 4
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .viewport, isSuppressed: false, gridRowsAboveBottom: 0
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .altScreenCursor, isSuppressed: false, gridRowsAboveBottom: 4
        ))
    }

    /// A rest in the slide's room, with the keyboard up, is off the followed bottom too.
    func testShownForARestInTheSlide() {
        let atBottom = state(total: 100, offset: 76, len: 24)
        XCTAssertTrue(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .viewport, isSuppressed: false, restsInSlide: true
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .viewport, isSuppressed: false, restsInSlide: false
        ))
        XCTAssertFalse(GhosttyScrollToBottomButton.isVisible(
            scrollState: atBottom, route: .viewport, isSuppressed: true, restsInSlide: true
        ))
    }

    func testRowsAboveBottom() {
        XCTAssertEqual(state(total: 100, offset: 70, len: 24).rowsAboveBottom, 6)
        XCTAssertEqual(state(total: 100, offset: 76, len: 24).rowsAboveBottom, 0)
        XCTAssertEqual(state(total: 10, offset: 0, len: 24).rowsAboveBottom, 0)
    }
}
