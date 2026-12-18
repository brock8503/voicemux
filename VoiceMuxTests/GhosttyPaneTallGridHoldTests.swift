import XCTest
@testable import VoiceMux

/// The tall grid's travel and rest under a held redraw frame: when the window stops being tall (`leaveTallScreen`), and
/// when the user rests in the grid after a reset came under it.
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

    /// A clear comes under a flick's coast from the bottom, before it rests: its reset waits for the hold's end. The
    /// coast then rests in the grid under the same hold. That rest is the newer place, and the hold's end keeps it
    /// rather than follow the bottom (the stalled tall repaint's unprompted jumps to the bottom).
    func testARestInTheGridUnderAHoldOutlivesAResetThatCameBeforeIt() {
        var grid = GhosttyPaneGridScroll()
        grid.take(targetRows: 50)
        grid.holdPin()
        grid.freeze()
        grid.reset()
        grid.userRest(atRows: 48, targetRows: 50)
        grid.releasePin()
        grid.thaw()
        XCTAssertEqual(grid.restRows, 48, "the hold's end dropped the rest for the reset that came before it")
        XCTAssertEqual(grid.travelRows, 50, "the rest's travel moved at the hold's end")

        // Rows pushed into the history after the rest still move it at the hold's end.
        var pushed = GhosttyPaneGridScroll()
        pushed.take(targetRows: 50)
        pushed.freeze()
        pushed.reset()
        pushed.userRest(atRows: 48, targetRows: 50)
        pushed.historyGrew(byRows: 3)
        XCTAssertTrue(pushed.thaw())
        XCTAssertEqual(pushed.restRows, 45)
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
