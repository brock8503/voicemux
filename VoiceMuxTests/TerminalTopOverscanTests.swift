import CoreGraphics
import XCTest
@testable import VoiceMux

@MainActor
final class TerminalTopOverscanTests: XCTestCase {
    override func tearDown() {
        TerminalTopOverscan.points = 0
        TerminalTopOverscan.screenBottom = 0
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
        XCTAssertEqual(TerminalTopOverscan.rows(cellHeight: 17, scale: 1), 7)
        // Rotating to a shorter bar recomputes the rows.
        TerminalTopOverscan.points = 40
        XCTAssertEqual(TerminalTopOverscan.rows(cellHeight: 17, scale: 1), 3)
    }

    // MARK: The grid's shift

    /// The grid moves down by what whole rows from the terminal's top edge leave short of the screen's bottom
    /// edge, so a row boundary lands exactly on that edge.
    func testTheShiftPutsARowBoundaryOnTheScreensBottomEdge() {
        let shift = TerminalTopOverscan.gridShift(screenBottom: 874, terminalTop: 120, cellHeight: 20, scale: 3)
        XCTAssertEqual(shift, 14, accuracy: 0.001)
        XCTAssertEqual((874 - (120 + shift)).truncatingRemainder(dividingBy: 20), 0, accuracy: 0.001)
    }

    /// In device pixels, so a cell height that isn't a whole number of points still lands rows on the edge.
    func testTheShiftWorksInDevicePixels() {
        // 52 px cells at 3x: 17.333 points.
        let cell: CGFloat = 52.0 / 3
        let shift = TerminalTopOverscan.gridShift(screenBottom: 874, terminalTop: 103, cellHeight: cell, scale: 3)
        XCTAssertLessThan(shift, cell)
        XCTAssertGreaterThanOrEqual(shift, 0)
        let pixelsBelow = ((874 - 103 - shift) * 3).rounded()
        XCTAssertEqual(pixelsBelow.truncatingRemainder(dividingBy: 52), 0)
        XCTAssertEqual(shift * 3, (shift * 3).rounded(), accuracy: 0.0001, "a whole number of pixels")
    }

    func testAnExactFitNeedsNoShift() {
        XCTAssertEqual(TerminalTopOverscan.gridShift(screenBottom: 860, terminalTop: 100, cellHeight: 20, scale: 2), 0)
    }

    func testNoShiftWithoutAScreen() {
        XCTAssertEqual(TerminalTopOverscan.gridShift(screenBottom: 0, terminalTop: 100, cellHeight: 20, scale: 2), 0)
        XCTAssertEqual(TerminalTopOverscan.gridShift(screenBottom: 860, terminalTop: 100, cellHeight: 0, scale: 2), 0)
        XCTAssertEqual(TerminalTopOverscan.gridShift(screenBottom: .infinity, terminalTop: 100, cellHeight: 20, scale: 2), 0)
    }

    /// The rows above the grid cover the shift too, so nothing opens under the top bar when the grid moves down.
    func testTopRowsCoverTheShift() {
        TerminalTopOverscan.points = 100
        TerminalTopOverscan.screenBottom = 874
        // 774 points below the terminal's top: 38 rows of 20 and 14 over, so the grid moves down 14.
        XCTAssertEqual(TerminalTopOverscan.gridShift(cellHeight: 20, scale: 3), 14, accuracy: 0.001)
        XCTAssertEqual(TerminalTopOverscan.rows(cellHeight: 20, scale: 3), 6, "114 points need 6 rows, 100 needed 5")
    }

    /// The screen's bottom is the window's height, which a sheet that pulls the view under it back (before iOS 26)
    /// doesn't change; the view's own bottom stands in only with no window.
    func testTheScreensBottomIsTheWindowsHeightWhateverTheViewsFrame() {
        XCTAssertEqual(TerminalTopOverscan.screenBottom(windowHeight: 874, viewBottom: 869.1), 874)
        XCTAssertEqual(TerminalTopOverscan.screenBottom(windowHeight: 874, viewBottom: 874), 874)
        XCTAssertEqual(TerminalTopOverscan.screenBottom(windowHeight: nil, viewBottom: 874), 874)
        XCTAssertEqual(TerminalTopOverscan.screenBottom(windowHeight: 0, viewBottom: 852), 852)
        XCTAssertEqual(TerminalTopOverscan.screenBottom(windowHeight: .nan, viewBottom: 852), 852)
    }
}
