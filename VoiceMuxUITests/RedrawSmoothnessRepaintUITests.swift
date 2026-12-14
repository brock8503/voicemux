import XCTest

/// A pane that repaints itself whole, every so often, while the user reads its history.
extension RedrawSmoothnessUITests {
    /// A dashboard or `watch` clears its screen and history (`ESC[2J ESC[3J`) and prints all its rows again inside one
    /// synchronized update, every 2 s, while the user is scrolled up some 30 rows. Each repaint holds the scrolled-up
    /// picture and puts the place back under it (`redraw.place`). The phone showed a shifted picture for about three
    /// frames at every repaint (the pipeline TUI's). The scroll probe watches every frame (`GhosttyScrollFrameOracle`)
    /// through five repaints: the picture never moves at rest.
    @MainActor
    func testARepaintingPaneKeepsTheScrolledPicturePut() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        launch(redraw: "repaint_every=2,sync_block=20", scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        try scrollUpIntoHistory(atLeast: 20, maxSwipes: 4, untilSettled: true)
        let before = try readRows()
        XCTAssertGreaterThanOrEqual(before.rowsAboveBottom, 20, "the swipes didn't scroll the pane up: \(before)")
        let mark = try eventMark()
        RunLoop.current.run(until: Date().addingTimeInterval(10.5))
        attachScreenshot("repainted")
        let events = try readEvents(since: mark)
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let held = events.filter { $0.name == "pane.cleared" && $0["held"] == "true" }.count
        let places = events.filter { $0.name == "redraw.place" }.count
        let counts = XCTAttachment(
            string: "cleared_held=\(held) places=\(places) rows_above_bottom_before=\(before.rowsAboveBottom)"
        )
        counts.name = "counts"
        counts.lifetime = .keepAlways
        add(counts)
        XCTAssertGreaterThanOrEqual(held, 3, "the repaints didn't hold the scrolled picture: \(events.map(\.name))")
        XCTAssertGreaterThanOrEqual(places, 3, "the place wasn't put back after the repaints: \(events.map(\.name))")
        let summary = report.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertTrue(summary.contains(" failures="), "the oracle's report couldn't be read: \(summary)")
        let moves = report.split(separator: "\n").filter { line in
            line.hasPrefix("! ") && !["dragJitter", "settle"].contains(where: { line.hasPrefix("! \($0) ") })
        }
        XCTAssertTrue(moves.isEmpty, "the picture moved at a repaint:\n" + moves.joined(separator: "\n")
            + "\n\n\(report)")
    }
}
