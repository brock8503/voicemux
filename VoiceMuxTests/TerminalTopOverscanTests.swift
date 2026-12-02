import CoreGraphics
import XCTest
@testable import VoiceMux

@MainActor
final class TerminalTopOverscanTests: XCTestCase {
    override func tearDown() {
        TerminalTopOverscan.points = 0
        super.tearDown()
    }

    func testPointsAreTheStatusBarTheTopBarAndOneRowBelow() {
        XCTAssertEqual(TerminalTopOverscan.gapRows, 1)
        XCTAssertEqual(TerminalTopOverscan.points(safeAreaTop: 59, topChromeHeight: 44, cellHeight: 17), 120)
        XCTAssertEqual(TerminalTopOverscan.points(safeAreaTop: 0, topChromeHeight: 40, cellHeight: 17), 57)
        // Before the cells are measured there is no row to add.
        XCTAssertEqual(TerminalTopOverscan.points(safeAreaTop: 59, topChromeHeight: 44, cellHeight: 0), 103)
        XCTAssertEqual(TerminalTopOverscan.points(safeAreaTop: -5, topChromeHeight: .nan, cellHeight: .nan), 0)
    }

    func testTheGapAddsOneWholeRow() {
        // Bars of 103 points need 7 rows of 17; with the gap row, tmux's first row is the 9th from the top edge.
        let bars = TerminalTopOverscan.rows(points: 103, cellHeight: 17)
        let withGap = TerminalTopOverscan.rows(
            points: TerminalTopOverscan.points(safeAreaTop: 59, topChromeHeight: 44, cellHeight: 17), cellHeight: 17
        )
        XCTAssertEqual(bars, 7)
        XCTAssertEqual(withGap, 8)
    }

    func testRowsRoundUpToCoverTheBars() {
        // 103 points of bars over 17-point rows: 6.06 rows, so 7 cover them.
        XCTAssertEqual(TerminalTopOverscan.rows(points: 103, cellHeight: 17), 7)
        // An exact fit takes no extra row.
        XCTAssertEqual(TerminalTopOverscan.rows(points: 102, cellHeight: 17), 6)
        XCTAssertEqual(TerminalTopOverscan.rows(points: 0.5, cellHeight: 17), 1)
    }

    func testNoRowsWithoutBarsOrCells() {
        XCTAssertEqual(TerminalTopOverscan.rows(points: 0, cellHeight: 17), 0)
        XCTAssertEqual(TerminalTopOverscan.rows(points: 103, cellHeight: 0), 0)
        XCTAssertEqual(TerminalTopOverscan.rows(points: 103, cellHeight: .infinity), 0)
        XCTAssertEqual(TerminalTopOverscan.rows(points: .infinity, cellHeight: 17), 0)
    }

    func testRowsAreCapped() {
        XCTAssertEqual(TerminalTopOverscan.rows(points: 1000, cellHeight: 10), TerminalTopOverscan.maximumRows)
    }

    func testRowsFollowThePublishedPointsAndAnnounceChanges() {
        let changed = expectation(forNotification: TerminalTopOverscan.didChange, object: nil)
        TerminalTopOverscan.points = 103
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(TerminalTopOverscan.rows(cellHeight: 17), 7)
        // Rotating to a shorter bar recomputes the rows.
        TerminalTopOverscan.points = 40
        XCTAssertEqual(TerminalTopOverscan.rows(cellHeight: 17), 3)
    }
}
