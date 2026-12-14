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

    /// The pipeline dashboard (swarm/pipeline/pipeline-tui.py) repaints itself whole every 1.5 s, byte for byte as
    /// it writes it, with a few rows changed each time, while the user is scrolled halfway up its history: every
    /// repaint leaves the same rows on screen, and the picture never moves at rest. The user's steps, 2026-12-13.
    @MainActor
    func testAPipelineRepaintKeepsTheRowsScrolledToPut() throws {
        try pipelineRepaintKeepsTheRowsPut(gridRest: false)
    }

    /// As above on the tall screen, scrolled halfway up the grid's rows, where the place rests in its region.
    @MainActor
    func testAPipelineRepaintOnTheTallScreenKeepsTheRowsScrolledToPut() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        try pipelineRepaintKeepsTheRowsPut(gridRest: true)
    }

    /// The `pipe line <n>` row a pane's rows start with, or nil.
    private func pipelineRow(_ rows: [String]) -> Int? {
        guard let top = rows.first(where: { $0.contains("pipe line ") }) else { return nil }
        return top.split(separator: " ").dropFirst(2).first.flatMap { Int($0) }
    }

    @MainActor
    private func pipelineRepaintKeepsTheRowsPut(gridRest: Bool) throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        launch(redraw: "pipeline_every=1.5,pipeline_stall=40", scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        // Its history is the dashboard's own once it has painted: what doesn't fit of its 98 rows, some 15.
        let painted = Date().addingTimeInterval(10)
        while try pipelineRow(readRows().rows) == nil, Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        if gridRest {
            let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25))
            let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        } else {
            try scrollUpIntoHistory(atLeast: 6, maxSwipes: 4, untilSettled: true)
        }
        let before = try readRows()
        XCTAssertNotNil(pipelineRow(before.rows), "no pipeline rows on screen: \(before)")
        let mark = try eventMark()
        // The rows probe reads the terminal, which a repaint may be halfway through under the frame on screen; the
        // scroll probe reads the picture drawn, its top line and where it sits, every frame.
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        attachScreenshot("pipeline-repainted")
        let events = try readEvents(since: mark)
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let log = XCTAttachment(string: events.map { event in
            event.name + " " + event.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
        }.joined(separator: "\n"))
        log.name = "events"
        log.lifetime = .keepAlways
        add(log)
        // Every repaint's clear holds the picture, or comes while a hold is up; none comes too late to hold it.
        let clears = events.filter { $0.name == "pane.cleared" }
        XCTAssertGreaterThanOrEqual(clears.count, 4, "too few repaints: \(events.map(\.name))")
        let unheld = clears.filter { !["held", "holding"].contains($0["reason"] ?? "") }
        XCTAssertTrue(unheld.isEmpty, "repaints not held: \(unheld.map { $0["reason"] ?? "-" })")
        let moves = report.split(separator: "\n").filter { line in
            line.hasPrefix("! ") && !["dragJitter", "settle"].contains(where: { line.hasPrefix("! \($0) ") })
        }
        XCTAssertTrue(moves.isEmpty, "the picture moved at a repaint:\n" + moves.joined(separator: "\n"))
    }
}
