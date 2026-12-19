@testable import VoiceMux
import XCTest

/// A cleared place is looked for by moving Ghostty's viewport to each screen of the history, reading its rows, and
/// moving it back (`findRows`). The renderer can draw a frame at one of those screens, and it can reach the screen
/// after the hold over the clear ends. Taken as the follow limit's stop, that frame dropped the rest in the tall grid
/// and the pane went to its bottom from 8 rows up (ScrollReplay's tall screen with main stalled, 163402 TallSt2).
@MainActor
extension TmuxTerminalSessionShutdownDrainTests {
    func testAFrameDrawnAtASearchsLookKeepsTheRestInTheGrid() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        surface.updateGridScroll { $0.rest(atRows: 12, targetRows: 20) }
        surface.rendererShowedFrame(drawnAt: surface.scrollState)
        XCTAssertNotNil(surface.followLimitRow, "the rest in the grid set no follow limit")

        // Drawn while the search looked at the history's first screen; the viewport is back at the bottom.
        surface.anchorSearch.look(at: 0, away: true)
        let live = surface.scrollState
        let look = GhosttySurfaceScrollState(total: live.total, offset: 0, len: live.len, cellOffset: 0)
        surface.rendererShowedFrame(drawnAt: look)

        XCTAssertEqual(surface.gridScroll.restRows, 12, "a frame at the search's look dropped the rest")
        XCTAssertNil(surface.gridScroll.pinLiftRows, "a frame at the search's look pinned the rest")

        await fixture.session.shutdown()
    }
}
