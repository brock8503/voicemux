import XCTest

// A slow drag through Claude Code's full clear and reprint: the finger is on the pane when the history is erased and
// printed again. Recorded for the before/after video of the place the terminal keeps across that.
extension RedrawSmoothnessUITests {
    /// When the clear comes, in seconds after the attach, and the busy pane's bottom line then (600 lines of
    /// scrollback, then a line every 100 ms).
    private static let dragClearAfter = 24
    private static let dragClearBottomLine = 600 + 10 * dragClearAfter

    /// Scrolls up two screens, then drags slowly down (into the history) from 3 s before the clear, holds the
    /// finger still across it, and drags back up. The video shows whether the picture stays under the finger.
    @MainActor
    func testASlowDragThroughAFullClearStaysUnderTheFinger() throws {
        launch(redraw: "clear_3j_after=\(Self.dragClearAfter)", scrollback: 600, settle: 0)
        try scrollUpIntoHistory(screens: 2, maxSwipes: 6, untilSettled: true)
        let before = try readRows()
        let topLine = before.rows.first.flatMap { row in
            row.range(of: #"line (\d+)"#, options: .regularExpression).flatMap { Int(row[$0].dropFirst(5)) }
        } ?? 0
        let bottom = topLine + before.rowsAboveBottom + before.length - 1
        let untilClear = Double(Self.dragClearBottomLine - bottom) / 10
        XCTAssertGreaterThan(untilClear, 3.5, "the clear came too soon after the swipes: \(before)")
        RunLoop.current.run(until: Date().addingTimeInterval(min(max(untilClear - 3, 0), 20)))
        let frame = terminal.frame
        let start = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        let low = CGPoint(x: start.x, y: start.y + 180)
        try TouchPath.play(from: start, [
            .hold(0.2), .move(to: low, over: 3), .hold(2.5), .move(to: start, over: 3), .hold(0.3),
        ])
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = try readRows()
        print("slowDragClear: before \(before) after \(after)")
        attachScreenshot("after-drag")
    }
}
