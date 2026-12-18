import XCTest

@testable import VoiceMux

/// The return drag after a clear (terminal's keep-place video, bdd443e6: slice 1 on kit 8c0dd7a88). A finger two
/// screens up the history drags a little further in, holds still while the pane clears and reprints the same
/// text, and drags back: the still finger held line 447 across the clear, and the first move back jumped the view
/// to about line 70. Every check of the other scenarios passed there, so this one also judges by the TEXT on screen
/// (`DrawnPlaceOracle.textContinuityFailures`), not only by the rows' numbers.
extension TmuxTerminalSessionShutdownDrainTests {
    /// The history as long as the video's (900 lines, the finger about 630 rows above the bottom), a drag 14 rows
    /// further in over 3 s, 2.5 s still while the reprint lands, then 14 rows back over 3 s.
    func testAReturnDragAfterAClearKeepsTheDrawnText() async throws {
        let lines = 900
        let replay = try await makeScrollReplay()
        try await replay.appendLines((ScrollReplayHarness.lineCount + 1)...lines)
        try await replay.rest(rowsAboveBottom: 630)
        let speed = 14 * Double(replay.cellHeight) / 3
        replay.beginDrag()
        try await replay.drag(rows: 14, pointsPerSecond: speed)
        replay.feedClearAndReprint(lines: 1...lines)
        try await replay.stay(seconds: 2.5)
        replay.mark("return")
        try await replay.drag(rows: -14, pointsPerSecond: speed)
        replay.endDrag()
        try await replay.stay(seconds: 0.3)
        let oracle = await replay.finish()

        let all = 0...(oracle.samples.last?.time ?? 0)
        let checks: [(String, [String])] = [
            ("samples that could not be read", oracle.readabilityFailures(in: all)),
            ("the text moved more than the finger", oracle.textContinuityFailures(slackRows: 1)),
            ("the text moved more than the finger on the way back",
             oracle.textContinuityFailures(slackRows: 1, in: oracle.window(from: "return"))),
            ("the picture moved more than the finger", oracle.continuityFailures(slackRows: 1)),
            ("the pane's bottom was drawn", oracle.bottomFailures(bottomLine: lines)),
            ("the picture left the finger's place", oracle.placeFailures(slackRows: 1)),
            ("the finger stopped moving the picture", oracle.movementFailures(in: oracle.window(from: "return"))),
            ("a frame's text was not its rows' lines", oracle.textFailures())
        ]
        for (what, failures) in checks where !failures.isEmpty {
            let shown = (oracle.notes + failures.prefix(6)).joined(separator: "\n")
            XCTFail("\(what), \(failures.count) time(s):\n\(shown)")
        }
        let attachment = XCTAttachment(string: oracle.log)
        attachment.name = "drawn-place-samples"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension ScrollReplayHarness {
    /// The program prints `lines` below the fixture's, as one chunk, and the pane takes them in: a history longer
    /// than the fixture's 200 lines. Before `rest`, so nothing of it is recorded. `lines` starts at 201, so row k
    /// stays `line k + 1`.
    func appendLines(_ lines: ClosedRange<Int>) async throws {
        XCTAssertEqual(lines.lowerBound, Self.lineCount + 1, "the lines must follow the fixture's")
        let output = lines.map { "%output %0 line \($0)" + #"\015\012"# + "\n" }.joined()
        fixture.session.controller.pump(Data(output.utf8))
        try await wait(for: "the pane to hold line \(lines.upperBound)") {
            surface.refreshInteractionState()
            return surface.scrollState.total > UInt64(lines.upperBound)
        }
    }
}
