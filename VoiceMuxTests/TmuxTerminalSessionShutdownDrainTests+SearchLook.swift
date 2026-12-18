import XCTest

@testable import VoiceMux

/// A held place's search moves Ghostty's viewport to look at other screens, under the frame the pane shows, and
/// puts it back. One that ended where it began cut the frame away at once, before the renderer had drawn the place
/// again, so a frame it drew of a look could reach the screen: ScrollReplay on the M6 drew rows 15 above the place
/// for a frame on its tall screen, 13 on its short one, the look's own step.
extension TmuxTerminalSessionShutdownDrainTests {
    func testASearchThatLookedElsewhereHoldsItsFrameUntilThePlaceIsDrawnAgain() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let anchor = GhosttyKeptScrollAnchor(
            position: .rowsAboveBottom(60, cellOffset: 0), topRows: ["not back yet", "nor this", "nor that"]
        )
        XCTAssertTrue(managed.restore(anchor), "rows not there are awaited")
        let start = managed.scrollState.offset
        var sets = 0
        managed.onViewportSetForTesting = { sets += 1 }

        managed.terminalDidChange()

        managed.onViewportSetForTesting = nil
        XCTAssertGreaterThan(sets, 1, "the search didn't look")
        XCTAssertEqual(managed.scrollState.offset, start, "the search didn't end where it began")
        XCTAssertEqual(managed.redrawHoldCause, .anchorSearch, "the frame was cut away before the place was drawn")
        for _ in 0..<100 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(managed.isHoldingRedraw, "the frame stayed")

        await fixture.session.shutdown()
    }
}
