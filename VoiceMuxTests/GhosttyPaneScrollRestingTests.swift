import XCTest

@testable import VoiceMux

final class GhosttyPaneScrollRestingTests: XCTestCase {
    /// A scroll comes to rest on a whole row, the nearest to where it was heading, so with the grid's shift a row
    /// boundary meets the screen's bottom edge and no row is cut there.
    func testAScrollRestsOnAWholeRow() {
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 103, cellHeight: 20, maxContentOffsetY: 2000), 100)
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 111, cellHeight: 20, maxContentOffsetY: 2000), 120)
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 0, cellHeight: 20, maxContentOffsetY: 2000), 0)
    }

    /// The bottom stays the bottom, which needn't be a whole number of rows from the top.
    func testTheBottomStaysTheBottom() {
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 1995, cellHeight: 20, maxContentOffsetY: 1997), 1997)
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 1997, cellHeight: 20, maxContentOffsetY: 1997), 1997)
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 2400, cellHeight: 20, maxContentOffsetY: 1997), 1997)
    }

    func testOutOfRangeAndBadInput() {
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: -40, cellHeight: 20, maxContentOffsetY: 2000), 0)
        XCTAssertEqual(GhosttyPaneScrollGeometry.restingContentOffsetY(target: 103, cellHeight: 0, maxContentOffsetY: 2000), 103)
    }
}
