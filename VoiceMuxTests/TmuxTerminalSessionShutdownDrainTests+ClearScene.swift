import XCTest
@testable import VoiceMux

extension TmuxTerminalSessionShutdownDrainTests {
    /// A clear's log line says whether the user's finger was on the pane's scroll, and where the live viewport and
    /// the frame on screen were, in rows above the bottom, so a phone log tells a clear during a drag from one at
    /// rest, and a frame drawn at the bottom from one drawn in the history. Counts only, never the rows.
    func testAClearsLogTellsTheFingerAndTheRowsShown() async throws {
        let (fixture, managed, _) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        managed.readFingerState = { GhosttyFingerState(touching: true, coasting: false) }
        let store = VoiceMuxLogger.shared.store
        store.clear()

        controller.pump(Data(#"%output %0 \033[2J\033[3J\033[H"#.utf8 + Data("\n".utf8)))
        await drain(controller)

        let cleared = logLines(store).first { $0.contains(" pane.cleared ") } ?? "no pane.cleared"
        XCTAssertTrue(cleared.contains(" touching=true"), cleared)
        XCTAssertTrue(cleared.contains(" coasting=false"), cleared)
        XCTAssertTrue(cleared.contains(" live_rows_up=60"), cleared)
        XCTAssertTrue(cleared.contains(" shown_rows_up="), cleared)
        XCTAssertFalse(cleared.contains("line "), "the log carries the rows' text: \(cleared)")

        await fixture.session.shutdown()
    }
}
