import XCTest

// Scrolling the redraw tests' busy pane up into its history.
extension RedrawSmoothnessUITests {
    /// Slow swipes down the terminal, a second apart, until the pane's history is scrolled at least `rows` rows up
    /// (and `screens` times the pane's length) or `maxSwipes` are spent (the caller's assertion then fails with its
    /// own message). With the tall screen on, the first rows of an upward drag scroll the tall grid's region of the
    /// document, not the history, by design, so one swipe that used to reach the history may not; with it off, the
    /// swipes the test always made are enough. `untilSettled` swipes again as soon as the last swipe's scroll has
    /// settled rather than a second later, for a test racing a redraw timed from the attach.
    @MainActor
    func scrollUpIntoHistory(
        atLeast rows: Int = 1, screens: Int = 0, maxSwipes: Int, untilSettled: Bool = false
    ) throws {
        for swipe in 1...maxSwipes {
            terminal.swipeDown(velocity: .slow)
            let now: Rows
            if untilSettled {
                now = try settledRows()
            } else {
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                now = try readRows()
            }
            let want = max(rows, screens * now.length)
            // The document's geometry is one more slow read; the racing test goes without it.
            let document = try untilSettled ? [:] : readDocument()
            print("scrollUpIntoHistory: swipe \(swipe): rowsAboveBottom=\(now.rowsAboveBottom) (want \(want))"
                + " travel=\(document["travel"] ?? -1) gridRest=\(document["gridRest"] ?? -1)"
                + " offsetY=\(document["offsetY"] ?? -1) \(now)")
            if now.rowsAboveBottom >= want { return }
        }
    }

    /// The pane's rows once a swipe's scroll has settled: the viewport at one offset in two reads a quarter second
    /// apart, its momentum spent, or after 5 s. New lines still come in under a scrolled-up viewport, which they
    /// don't move.
    @MainActor
    private func settledRows() throws -> Rows {
        let deadline = Date().addingTimeInterval(5)
        var last = try readRows()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let now = try readRows()
            if now.offset == last.offset, !now.isHeld { return now }
            last = now
        }
        return last
    }
}
