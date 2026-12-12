import XCTest
@testable import VoiceMux

/// A full-screen program's first frames come at the rows it had: the pane shows only the rows tmux gives it.
final class GhosttyAlternateScreenRowsTests: XCTestCase {
    func testTheTallScreenGivesAFullScreenProgramItsRowsBeforeItIsOnTheAlternateScreen() {
        let policy = TmuxClientSizePolicy(visibleRows: 35, columns: 50, factor: 2.5, altRows: 33)
        XCTAssertEqual(policy.rowsOnAlternateScreen, 33)
        XCTAssertFalse(policy.usesAltRows, "the shell's rows are sent until the program is on its alternate screen")
        XCTAssertEqual(policy.rows, 88)
    }

    func testTodaysSizeWithTheKeyboardDownGivesTheRowsTmuxHas() {
        let down = TmuxClientSizePolicy(visibleRows: 35, columns: 50, factor: 1, altRows: 33)
        XCTAssertNil(down.rowsOnAlternateScreen)
        let keyboardUp = TmuxClientSizePolicy(
            visibleRows: 35, columns: 50, factor: 1, altRows: 20, isKeyboardCovering: true
        )
        XCTAssertEqual(keyboardUp.rowsOnAlternateScreen, 20)
    }

    func testTheRowsSentOnTheAlternateScreenAreTheProgramsRows() {
        let policy = TmuxClientSizePolicy(
            visibleRows: 35, columns: 50, factor: 2.5, altRows: 33, focusedPaneOnAlternateScreen: true
        )
        XCTAssertTrue(policy.usesAltRows)
        XCTAssertEqual(policy.rows, policy.rowsOnAlternateScreen)
        let none = TmuxClientSizePolicy(
            visibleRows: 35, columns: 50, factor: 2.5, altRows: 0, focusedPaneOnAlternateScreen: true
        )
        XCTAssertNil(none.rowsOnAlternateScreen)
        XCTAssertFalse(none.usesAltRows)
    }

    func testTheFloorIsTheProgramsLastRowsBottom() {
        let floor = GhosttyPaneScrollContainerView.alternateScreenFloor(
            firstRowY: 120.5, rows: 33, cellHeight: 13, paneBottom: 900
        )
        XCTAssertEqual(floor, 120.5 + 33 * 13)
    }

    func testNoFloorShowsThePaneWhole() {
        typealias View = GhosttyPaneScrollContainerView
        XCTAssertNil(View.alternateScreenFloor(firstRowY: 0, rows: nil, cellHeight: 13, paneBottom: 900))
        XCTAssertNil(View.alternateScreenFloor(firstRowY: 0, rows: 0, cellHeight: 13, paneBottom: 900))
        XCTAssertNil(View.alternateScreenFloor(firstRowY: 0, rows: 33, cellHeight: 0, paneBottom: 900))
        XCTAssertNil(View.alternateScreenFloor(firstRowY: .nan, rows: 33, cellHeight: 13, paneBottom: 900))
        // A pane that ends above the program's last row (a top pane of a split) has nothing below it to hide.
        XCTAssertNil(View.alternateScreenFloor(firstRowY: 0, rows: 33, cellHeight: 13, paneBottom: 400))
        XCTAssertNil(View.alternateScreenFloor(firstRowY: 0, rows: 33, cellHeight: 13, paneBottom: 429))
    }
}
