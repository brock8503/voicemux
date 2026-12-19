import XCTest

@testable import VoiceMux

/// tmux's clear wake for a pane scrolled up waits for the app to tell Ghostty's viewport its place again after the
/// clear moved it to the bottom (`TmuxClearWakeHolds`). The tell is heard once Ghostty has it, and every time, even a
/// tell of the row the app last read back: after a clear that read is stale, Ghostty sits at its bottom.
extension TmuxTerminalSessionShutdownDrainTests {
    func testEveryTellOfTheViewportIsHeardAfterGhosttyHasIt() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        var events: [String] = []
        managed.onViewportSetForTesting = { events.append("set") }
        managed.onViewportTold = { events.append("told") }
        let row = managed.scrollState.offset

        _ = managed.scrollToPosition(row: row, cellOffset: 0)
        _ = managed.scrollToPosition(row: row, cellOffset: 0)

        managed.onViewportSetForTesting = nil
        managed.onViewportTold = nil
        XCTAssertEqual(events, ["set", "told", "set", "told"], "a tell unheard, or heard before Ghostty had it")

        await fixture.session.shutdown()
    }
}
