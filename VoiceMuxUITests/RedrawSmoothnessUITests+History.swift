import XCTest

// The redraw tests' busy pane: waiting for its content, and scrolling it up into its history.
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

    /// Waits up to 5 s for the pane to show its content, so a test doesn't act on a pane still empty: launch returns
    /// once the pane takes input, which can be before tmux's capture of the pane has drawn. Seeded with history
    /// (`fromHistory`), the pane has it once its rows probe has rows above the viewport; without, once the screen's
    /// rows are filled. A launch that waited a second on an element already there (`waitForExistence`) hid this; with
    /// tenth-of-a-second waits, two swipes landed on the empty pane and scrolled nothing (train82). A pane that never
    /// fills is left to the test's own assertions.
    @MainActor
    func waitForPaneContent(fromHistory: Bool) {
        let probe = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        XCTAssertTrue(probe.exists, "no pane rows probe")
        let deadline = Date().addingTimeInterval(5)
        var last = (probe.value as? String).flatMap(Rows.init)
        while Date() < deadline {
            if let rows = last, fromHistory ? rows.maxRow > 0 : rows.filledRows >= rows.length { return }
            pauseBriefly()
            last = (probe.value as? String).flatMap(Rows.init)
        }
        print("waitForPaneContent: the pane didn't fill in 5 s: \(last.map(String.init(describing:)) ?? "no rows")")
    }

    /// A tenth of a second on the main run loop, which keeps serving XCTest, between reads of a probe that had no rows.
    @MainActor
    func pauseBriefly() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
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
