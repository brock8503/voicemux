@testable import VoiceMux
import XCTest

/// A rest in the tall grid has Ghostty's viewport stop at the place's row rather than follow its bottom past it (the
/// follow limit). A clear erases the history that row was in, and Ghostty moves the limit's tracked row to the top of
/// what is left rather than dropping it. Main drops the limit when it hears of the clear, but a stalled main hears
/// after the writer has fed the clear and its reprint: the reprint stopped the viewport at row 1, and the pane went
/// from the place 16 rows down to row 1 over the pipeline dashboard (ScrollReplay's tall screen with main stalled).
@MainActor
extension TmuxTerminalSessionShutdownDrainTests {
    func testAClearFedBeforeMainHearsOfItLeavesTheViewportFollowingTheReprint() async throws {
        let (fixture, surface) = try await makeGridFixture()
        defer { fixture.window.isHidden = true }
        surface.updateGridScroll { $0.rest(atRows: 12, targetRows: 20) }
        surface.rendererShowedFrame(scroll: surface.scrollState)
        XCTAssertNotNil(surface.followLimitRow, "the rest in the grid set no follow limit")

        let controller = try XCTUnwrap(fixture.session.controller)
        let rows = (0..<120).map { "reprint \($0)" }.joined(separator: #"\015\012"#)
        let reprint = #"%output %0 \033[?2026h\033[H\033[2J\033[3J"# + rows + #"\033[?2026l"# + "\n"
        controller.pump(Data(reprint.utf8))
        // Main is stalled: the writer feeds the clear and its reprint before main's hop for the clear runs.
        controller.queue.sync {}

        let scroll = surface.controlSurface.interactionState().scrollState
        XCTAssertGreaterThanOrEqual(scroll.offset, scroll.maxRow, "the reprint stopped the viewport at the old limit")

        await fixture.session.shutdown()
    }
}
