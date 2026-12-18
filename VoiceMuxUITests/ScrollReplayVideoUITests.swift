import XCTest

/// Video probe: the slow scroll jump's finger script (ScrollReplay, probe ffb426c9) on the tall screen with main
/// stalled as each pipeline repaint arrives, for a before/after video of a clear under a rest in the tall grid's
/// travel. No place probe: the video is the evidence.
extension RedrawSmoothnessUITests {
    @MainActor
    func testScrollReplayVideoOnTheTallScreenWithMainStalled() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "pipeline_every=0.5,pipeline_marks,pipeline_stall=30", scrollback: 160)
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        videoSlowDrag(from: 0.25, to: 0.65, hold: 2)
        videoSlowDrag(from: 0.65, to: 0.3, hold: 2)
        for _ in 0..<3 { videoSlowDrag(from: 0.4, to: 0.46, hold: 0.7) }
        videoFlick(from: 0.35, to: 0.43, caught: false)
        videoFlick(from: 0.5, to: 0.42, caught: true)
        attachScreenshot("scroll-replay-video")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard came up: a move read as a tap")
    }

    /// The short replay with the tall screen on and "Tall terminal" off, as a user who turned it off has it.
    @MainActor
    func testScrollReplayVideoWithTallTerminalOff() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TALL_TERMINAL"] = "0"
        try testScrollReplayVideoOnTheShortScreen(tallScreen: "1")
    }

    @MainActor
    func testScrollReplayVideoOnTheShortScreen() throws {
        try testScrollReplayVideoOnTheShortScreen(tallScreen: "0")
    }

    @MainActor
    private func testScrollReplayVideoOnTheShortScreen(tallScreen: String) throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = tallScreen
        launch(redraw: "pipeline_every=0.5,pipeline_marks", scrollback: 160)
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        var printed = 0
        var trace = ""
        printTrace(after: &printed, into: &trace)
        videoSlowDrag(from: 0.25, to: 0.65, hold: 2)
        printTrace(after: &printed, into: &trace)
        videoSlowDrag(from: 0.65, to: 0.3, hold: 2)
        printTrace(after: &printed, into: &trace)
        for _ in 0..<3 {
            videoSlowDrag(from: 0.4, to: 0.46, hold: 0.7)
            printTrace(after: &printed, into: &trace)
        }
        videoFlick(from: 0.35, to: 0.43, caught: false)
        printTrace(after: &printed, into: &trace)
        videoFlick(from: 0.5, to: 0.42, caught: true)
        printTrace(after: &printed, into: &trace)
        attachScreenshot("scroll-replay-video-short")
        let attachment = XCTAttachment(string: trace)
        attachment.name = "satrace"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Probe: prints the log events probe's lines numbered after `printed`, each as `SAT <line>`.
    @MainActor
    private func printTrace(after printed: inout Int, into trace: inout String) {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        let text = probe.value as? String ?? ""
        for line in text.split(separator: "\n") {
            guard let number = Int(line.split(separator: " ").first ?? ""), number > printed else { continue }
            trace += "SAT \(line)\n"
            printed = number
        }
    }

    /// A drag at 90 points a second, between heights given as parts of the screen, the finger then held down and
    /// still for `hold` seconds; then a moment at rest. Down the screen scrolls up into the history.
    @MainActor
    private func videoSlowDrag(from top: CGFloat, to bottom: CGFloat, hold: TimeInterval) {
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: top))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: bottom))
        start.press(
            forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(90), thenHoldForDuration: hold
        )
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    }

    /// A short stroke let go at 450 points a second, which coasts some 16 rows; `caught` stops the coast with a
    /// touch after 0.15 s. Then the pane rests.
    @MainActor
    private func videoFlick(from first: CGFloat, to last: CGFloat, caught: Bool) {
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: first))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: last))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(450), thenHoldForDuration: 0)
        if caught {
            // A short slow drag stops the coast where it is; a touch that hardly moves would be a tap, which raises
            // the keyboard.
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let point = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            point.press(
                forDuration: 0.05, thenDragTo: point.withOffset(CGVector(dx: 0, dy: last > first ? 24 : -24)),
                withVelocity: .slow, thenHoldForDuration: 0.1
            )
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }
}
