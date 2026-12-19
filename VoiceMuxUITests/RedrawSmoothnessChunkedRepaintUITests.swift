import XCTest

/// The pipeline dashboard's repaint as the phone got it: 113 rows in one synchronized update, in two parts 40 ms
/// apart, so main lays the pane out between them with the history the clear emptied not yet filled again
/// (`pipeline_split`, `pipeline_gap`). On the phone the held frame of the pane scrolled up followed the live surface
/// down the shrunk content, 44 rows, until the second part came (`redraw.heldMoved` dy=-982.7 then +982.7, the
/// pipeline pane, 2026-12-19).
extension RedrawSmoothnessUITests {
    @MainActor
    func testAPipelineRepaintInPartsOnTheTallScreenKeepsTheHeldFramePut() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        launch(redraw: "pipeline_every=1.5,pipeline_rows=113,pipeline_split=2,pipeline_gap=40", scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        try scrollUpIntoHistory(atLeast: 20, maxSwipes: 4, untilSettled: true)
        let before = try readRows()
        XCTAssertGreaterThanOrEqual(before.rowsAboveBottom, 20, "the swipes didn't scroll the pane up: \(before)")
        let mark = try eventMark()
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        attachScreenshot("pipeline-repainted-in-parts")
        let events = try readEvents(since: mark)
        let report = (oracle.value as? String) ?? ""
        for (name, text) in [("oracle", report), ("events", events.map { event in
            event.name + " " + event.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
        }.joined(separator: "\n"))] {
            let attachment = XCTAttachment(string: text)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let clears = events.filter { $0.name == "pane.cleared" }
        XCTAssertGreaterThanOrEqual(clears.count, 4, "too few repaints: \(events.map(\.name))")
        let moves = report.split(separator: "\n").filter { line in
            line.hasPrefix("! ") && !["dragJitter", "settle"].contains(where: { line.hasPrefix("! \($0) ") })
        }
        XCTAssertTrue(moves.isEmpty, "the picture moved at a repaint:\n" + moves.joined(separator: "\n"))
    }
}
