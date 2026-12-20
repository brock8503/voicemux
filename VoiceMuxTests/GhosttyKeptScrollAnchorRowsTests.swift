import XCTest

@testable import VoiceMux

/// A kept place is found again by its top rows. A program that repaints its whole screen (Claude Code's status line
/// and spinner, a pipeline's tick) rewrites some of those rows each time, so the place is found by most of its rows,
/// whole and in order, not only by all of them.
final class GhosttyKeptScrollAnchorRowsTests: XCTestCase {
    private let anchor = GhosttyKeptScrollAnchor(
        position: .rowsAboveBottom(9, cellOffset: 0),
        topRows: ["pipe line 21 tick 8", "pipe line 22 steady", "pipe line 23 steady"]
    )

    func testATopRowRewrittenSinceStillMatchesByTheOthers() {
        let screen = ["pipe line 20 steady", "pipe line 21 tick 9", "pipe line 22 steady", "pipe line 23 steady"]
        XCTAssertTrue(anchor.rowsMostlyMatch(screen, at: 1))
        XCTAssertFalse(anchor.rowsMostlyMatch(screen, at: 0))
    }

    func testAMiddleRowRewrittenSinceStillMatches() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(9, cellOffset: 0),
            topRows: ["header of the reply", "⠋ Thinking 3s", "body row two"]
        )
        XCTAssertTrue(anchor.rowsMostlyMatch(["header of the reply", "⠙ Thinking 4s", "body row two"], at: 0))
    }

    func testOneRowOfThreeIsNotEnough() {
        let screen = ["pipe line 21 tick 9", "pipe line 22 steady", "pipe line 99 other"]
        XCTAssertFalse(anchor.rowsMostlyMatch(screen, at: 0))
    }

    func testRowsMatchWholeNotAsPartOfALongerRow() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["line 14 tick", "line 15", "line 16"]
        )
        XCTAssertFalse(anchor.rowsMostlyMatch(["line 140 tick", "line 150", "line 160"], at: 0))
    }

    func testRowsPastTheScreensEndDontMatch() {
        XCTAssertFalse(anchor.rowsMostlyMatch(["pipe line 20 steady", "pipe line 21 tick 8"], at: 1))
    }

    /// Two of three rows there and the third past the screen's end is not most of them: the third may differ.
    func testARowPastTheScreensEndIsNotARewrittenOne() {
        let screen = ["pipe line 21 tick 8", "pipe line 22 steady"]
        XCTAssertFalse(anchor.rowsMostlyMatch(screen, at: 0))
        XCTAssertTrue(anchor.rowsMostlyMatch(screen + ["pipe line 23 tick 9"], at: 0))
    }

    func testBlankRowsCountForNothing() {
        let anchor = GhosttyKeptScrollAnchor(position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["", "", "a"])
        XCTAssertFalse(anchor.rowsMostlyMatch(["", "", "b"], at: 0))
    }

    func testTooLittleTextInTheMatchingRowsIsNotEnough() {
        let anchor = GhosttyKeptScrollAnchor(position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["x 1", "y", "z"])
        XCTAssertFalse(anchor.rowsMostlyMatch(["x 2", "y", "z"], at: 0), "two one-letter rows are everywhere")
    }

    /// Rows of only spaces are blank: they neither make the majority nor stand in for text, so one row left with
    /// text (here a line every screen of a pipeline has) does not find the place by itself.
    func testWhitespaceOnlyRowsDontMakeTheMajority() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["    ", "\t ", "pipe line 22 steady"]
        )
        XCTAssertFalse(anchor.rowsMostlyMatch(["", "", "pipe line 22 steady"], at: 0))
        XCTAssertFalse(anchor.rowsMostlyMatch(["x", "y", "pipe line 22 steady"], at: 0))
    }

    /// A row repeated (a rule, a log line) is one row's worth: two copies of it are in many places in history.
    func testIdenticalRowsCountOnce() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["──────────", "──────────", "⠋ Thinking 3s"]
        )
        XCTAssertFalse(anchor.rowsMostlyMatch(["──────────", "──────────", "⠙ Thinking 4s"], at: 0))
    }

    /// Two different rows matched, the third rewritten, still find it.
    func testTwoDifferentRowsWithARepeatedOneStillMatch() {
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(9, cellOffset: 0), topRows: ["──────────", "pipe line 22", "⠋ Thinking 3s"]
        )
        XCTAssertTrue(anchor.rowsMostlyMatch(["──────────", "pipe line 22", "⠙ Thinking 4s"], at: 0))
    }

    /// The check that a held place is still on screen compares as the search does: a status row rewritten in place
    /// leaves it showing, so no search runs at each repaint.
    func testAHeldPlaceWithARewrittenRowIsStillShowing() {
        let rows = ["pipe line 21 tick 9", "pipe line 22 steady", "pipe line 23 steady", "pipe line 24 tick 9"]
        XCTAssertTrue(GhosttyHeldAnchorPolicy.isShowing(anchor, in: rows))
        XCTAssertFalse(GhosttyHeldAnchorPolicy.isShowing(anchor, in: Array(rows.dropFirst())))
    }
}
