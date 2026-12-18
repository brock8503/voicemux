import XCTest

// A slow drag through Claude Code's full clear and reprint: the finger is on the pane when the history is erased and
// printed again, streaming in for longer than the terminal's first wait for it.
extension RedrawSmoothnessUITests {
    /// When the clear comes, in seconds after the attach, and the busy pane's bottom line then (600 lines of
    /// scrollback, then a line every 100 ms).
    private static let dragClearAfter = 24
    private static let dragClearBottomLine = 600 + 10 * dragClearAfter

    /// The line number on the pane's top row (`pane 0 line N`).
    private static func topLine(of rows: Rows) -> Int? {
        rows.rows.first.flatMap { row in
            row.range(of: #"line (\d+)"#, options: .regularExpression).flatMap { Int(row[$0].dropFirst(5)) }
        }
    }

    /// Scrolls up two screens, then drags slowly down (into the history) from 3 s before the clear, holds the
    /// finger still across it, and drags back up: the place ends where it started.
    @MainActor
    func testASlowDragThroughAFullClearStaysUnderTheFinger() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_TRACE"] = "1"
        launch(redraw: "clear_3j_after=\(Self.dragClearAfter)", scrollback: 600, settle: 0)
        try scrollUpIntoHistory(screens: 2, maxSwipes: 6, untilSettled: true)
        let before = try readRows()
        let topLine = Self.topLine(of: before) ?? 0
        let bottom = topLine + before.rowsAboveBottom + before.length - 1
        let untilClear = Double(Self.dragClearBottomLine - bottom) / 10
        XCTAssertGreaterThan(untilClear, 3.5, "the clear came too soon after the swipes: \(before)")
        RunLoop.current.run(until: Date().addingTimeInterval(min(max(untilClear - 3, 0), 20)))
        let frame = terminal.frame
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        let low = CGPoint(x: start.x, y: start.y + 180)
        try TouchPath.play(from: start, [
            .hold(0.2), .move(to: low, over: 3), .hold(2.5), .move(to: start, over: 3), .hold(0.3)
        ])
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = try readRows()
        print("slowDragClear: before \(before) after \(after)")
        // Probe: what moved the scroll offset through the clear and the drag back (`GhosttyScrollTrace`).
        let probe = app.descendants(matching: .any)["terminal.scrollTrace"].firstMatch
        let trace = probe.value as? String ?? "no scroll trace probe"
        print("M6TRACE-BEGIN")
        trace.split(separator: "\n").forEach { print($0) }
        print("M6TRACE-END")
        attachScreenshot("after-drag")
        // The drag went down and back up by as much, so the place ends where it started, give or take the
        // pan's slop; a place dropped while the reprint streams in jumps hundreds of rows.
        let afterTop = Self.topLine(of: after) ?? 0
        XCTAssertLessThan(abs(afterTop - topLine), 12, "the drag back left the finger's place: \(before) \(after)")
    }
}
