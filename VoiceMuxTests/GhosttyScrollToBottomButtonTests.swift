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

/// The scroll to bottom button's count of new lines: rows output added below the view while it is off the followed
/// bottom, never the user's own scrolling.
final class GhosttyNewRowsBelowTests: XCTestCase {
    func testOnlyOutputCountsAsNewRows() {
        var rows = GhosttyNewRowsBelow()
        XCTAssertFalse(rows.update(newestRow: 100, rows: 50, showsFollowedBottom: true))
        // The user scrolls up: no row came.
        XCTAssertFalse(rows.update(newestRow: 100, rows: 50, showsFollowedBottom: false))
        XCTAssertEqual(rows.count, 0)
        // Output comes while the view is up.
        XCTAssertTrue(rows.update(newestRow: 108, rows: 50, showsFollowedBottom: false))
        XCTAssertEqual(rows.count, 8)
        // The user scrolls further up, then output again.
        XCTAssertFalse(rows.update(newestRow: 108, rows: 50, showsFollowedBottom: false))
        XCTAssertTrue(rows.update(newestRow: 111, rows: 50, showsFollowedBottom: false))
        XCTAssertEqual(rows.count, 11)
    }

    func testTheCountResetsAtTheFollowedBottom() {
        var rows = GhosttyNewRowsBelow()
        rows.update(newestRow: 100, rows: 50, showsFollowedBottom: false)
        rows.update(newestRow: 108, rows: 50, showsFollowedBottom: false)
        XCTAssertTrue(rows.update(newestRow: 110, rows: 50, showsFollowedBottom: true), "the bottom shows")
        XCTAssertEqual(rows.count, 0)
        // Output at the bottom is seen as it comes.
        rows.update(newestRow: 120, rows: 50, showsFollowedBottom: true)
        XCTAssertEqual(rows.count, 0)
        rows.update(newestRow: 120, rows: 50, showsFollowedBottom: false)
        rows.update(newestRow: 124, rows: 50, showsFollowedBottom: false)
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.reset(newestRow: 124, rows: 50), "the scroll to bottom button")
        XCTAssertEqual(rows.count, 0)
    }

    /// A resize renumbers the rows, and a clear takes them away: neither is output below the view.
    func testAResizeOrAClearIsNoNewRows() {
        var rows = GhosttyNewRowsBelow()
        rows.update(newestRow: 100, rows: 50, showsFollowedBottom: false)
        rows.update(newestRow: 130, rows: 20, showsFollowedBottom: false)
        XCTAssertEqual(rows.count, 0, "fewer rows on screen push rows into the history")
        rows.update(newestRow: 10, rows: 20, showsFollowedBottom: false)
        rows.update(newestRow: 13, rows: 20, showsFollowedBottom: false)
        XCTAssertEqual(rows.count, 3, "counts on from the clear")
    }

    /// With the tall grid the newest row is Ghostty's bottom row plus the grid's travel: rows output added in the
    /// grid's region under a rest there count as those it pushed into the history do.
    func testRowsPushedUnderARestInTheGridCount() {
        var rows = GhosttyNewRowsBelow()
        rows.update(newestRow: GhosttyNewRowsBelow.newestRow(maxRow: 300, travelRows: 10), rows: 90,
                    showsFollowedBottom: false)
        rows.update(newestRow: GhosttyNewRowsBelow.newestRow(maxRow: 300, travelRows: 14), rows: 90,
                    showsFollowedBottom: false)
        rows.update(newestRow: GhosttyNewRowsBelow.newestRow(maxRow: 306, travelRows: 14), rows: 90,
                    showsFollowedBottom: false)
        XCTAssertEqual(rows.count, 10)
    }

    func testTheButtonSaysHowManyLinesCame() {
        XCTAssertNil(GhosttyNewRowsBelow.label(0))
        XCTAssertEqual(GhosttyNewRowsBelow.label(8), "8 new")
        XCTAssertEqual(GhosttyNewRowsBelow.label(99), "99 new")
        XCTAssertEqual(GhosttyNewRowsBelow.label(100), "99+ new")
    }
}
