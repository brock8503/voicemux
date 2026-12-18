@testable import VoiceMux
import XCTest

/// A scroll that comes to rest while main is behind the feed: the feed already took a clear and its reprint, whose
/// erased history sent Ghostty's viewport to its bottom, and main hasn't heard the clear yet.
@MainActor
extension TmuxTerminalSessionShutdownDrainTests {
    /// The rest keeps the place main shows, at the scroll position main last read: its rows are the ones main shows
    /// there, never the bottom's, which the clear's search would then find at the bottom and put on screen (the
    /// pane at its bottom for a repaint, where a flick settled over the pipeline dashboard with main stalled).
    func testARestBehindAFedClearKeepsThePlaceItShows() async throws {
        let (fixture, managed, before) = try await scrolledUpFixture()
        defer { fixture.window.isHidden = true }
        let controller = try XCTUnwrap(fixture.session.controller)
        let rows = (1...200).map { "line \($0)" }.joined(separator: #"\015\012"#)
        let reprint = #"%output %0 \033[?2026h\033[H\033[2J\033[3J"# + rows + #"\015\012\033[?2026l"# + "\n"

        controller.pump(Data(reprint.utf8))
        // The feed takes the clear and its reprint; main hears nothing of it yet.
        controller.queue.sync {}
        managed.noteScrollRested()
        let anchor = try XCTUnwrap(managed.scrolledAnchor, "the rest kept no place")
        XCTAssertEqual(anchor.position, .rowsAboveBottom(60, cellOffset: 0))
        XCTAssertEqual(anchor.topRows, Array(before.prefix(anchor.topRows.count)), "the rest kept the bottom's rows")

        for _ in 0..<3 { await drain(controller) }
        for _ in 0..<200 where managed.isHoldingRedraw { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(managed.isHoldingRedraw, "the clear's hold never ended")
        managed.refreshInteractionState()
        XCTAssertEqual(managed.scrollState.rowsAboveBottom, 60, "the clear put the pane elsewhere")
        XCTAssertEqual(try XCTUnwrap(managed.readViewportRowsForTesting()).prefix(3), before.prefix(3))

        await fixture.session.shutdown()
    }
}
