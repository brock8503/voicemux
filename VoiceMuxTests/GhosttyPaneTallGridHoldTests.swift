import XCTest
@testable import VoiceMux

/// The tall grid's travel under a held redraw frame, when the window stops being tall (`leaveTallScreen`).
final class GhosttyPaneTallGridHoldTests: XCTestCase {
    /// A split's pane stops being tall before tmux's new size reaches its surface: the held frame, the zoomed pane's
    /// tall grid, keeps its rows' place, as its travel places it, until the hold ends; then nothing travels.
    func testAHoldOverATallFrameKeepsItsRowsPlaceWhenTheWindowStopsBeingTall() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 50)
        grid.freeze()
        XCTAssertFalse(grid.leaveTallScreen(), "leaving the tall screen moved the held picture")
        XCTAssertEqual(grid.travelRows, 50, "the held tall frame is shown from its grid's top")
        XCTAssertTrue(grid.thaw(), "the hold's end didn't report the travel asked for under it")
        XCTAssertTrue(grid.leaveTallScreen())
        XCTAssertEqual(grid.travelRows, 0)
        XCTAssertNil(grid.restRows)
    }

    /// With no hold, leaving the tall screen stops the travel and the rest at once, as before.
    func testWithNoHoldLeavingTheTallScreenStopsTheTravel() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 12)
        grid.rest(atRows: 4, targetRows: 12)
        XCTAssertTrue(grid.leaveTallScreen())
        XCTAssertEqual(grid.travelRows, 0)
        XCTAssertNil(grid.restRows)
        XCTAssertFalse(grid.leaveTallScreen())
    }
}
