import XCTest

/// A flick over the pipeline dashboard on the tall screen, as the user reads it: the scroll coasts and settles with the
/// finger up while the dashboard clears and repaints itself every 1.5 s.
extension RedrawSmoothnessUITests {
    /// A flick up from the followed bottom coasts through the dashboard's repaints and settles: no repaint moves the
    /// picture under the coast or after it settles. The user, 2026-12-18: the jumping shows most after a flick.
    @MainActor
    func testAFlickOverAPipelineRepaintOnTheTallScreenSettlesPut() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        launch(redraw: "pipeline_every=1.5,pipeline_stall=40", scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let mark = try eventMark()
        for _ in 0..<2 {
            let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
            let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.55))
            start.press(forDuration: 0.02, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        attachScreenshot("flick-settled")
        let events = try readEvents(since: mark)
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let clears = events.filter { $0.name == "pane.cleared" }
        XCTAssertGreaterThanOrEqual(clears.count, 4, "too few repaints: \(events.map(\.name))")
        let moves = report.split(separator: "\n").filter { line in
            line.hasPrefix("! ") && !["dragJitter", "settle"].contains(where: { line.hasPrefix("! \($0) ") })
        }
        XCTAssertTrue(moves.isEmpty, "the picture moved at a repaint after a flick:\n" + moves.joined(separator: "\n")
            + "\n\n\(report)")
    }
}
