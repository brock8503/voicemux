import XCTest

/// The scroll render matrix (user OK 2026-12-15). The pipeline dashboard (swarm/pipeline/pipeline-tui.py) clears its
/// screen and history and paints every row again, while the user scrolls its history in each way and at each speed.
/// The rows probe (`GhosttyRowMarkOracle`, `VOICEMUX_UI_TEST_ROW_ORACLE`) reads every frame on screen from its pixels:
/// each row is the one after the row above it, from one repaint, with no blend of two pictures and no row cut short.
/// The phone showed wrong and stale rows while scrolling such a pane and after. Off unless `VOICEMUX_SCROLL_MATRIX=1`
/// reaches the test runner, as the soaks are: it takes 4 minutes, so it runs on demand.
extension RedrawSmoothnessUITests {
    /// How the user moves the history.
    enum MatrixMotion: String, CaseIterable {
        /// A finger held at the end, so nothing coasts.
        case drag
        /// A short stroke let go moving: a short coast.
        case swipe
        /// A long stroke let go moving: a long coast.
        case fling
        /// A fling stopped by a touch while it coasts.
        case caught
    }

    /// The finger's speeds, in points a second: slow, middling, fast.
    static let matrixSpeeds: [CGFloat] = [400, 1500, 4000]

    /// Each motion at each speed while the dashboard repaints every 0.4 s, so a clear lands inside every motion.
    @MainActor
    func testTheScrollMatrixWhileThePaneRepaintsDrawsEveryRowInOrder() throws {
        try scrollMatrix(repaintEvery: 0.4)
    }

    /// The same with the dashboard painted once and still: what scrolling alone draws.
    @MainActor
    func testTheScrollMatrixOverAStillPaneDrawsEveryRowInOrder() throws {
        try scrollMatrix(repaintEvery: 3600)
    }

    @MainActor
    private func scrollMatrix(repaintEvery seconds: Double) throws {
        // Off in trains for its 4 minutes: run 20261215-213758 caught the clear's crossfade, 230531 the fix.
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(
            env["VOICEMUX_SCROLL_MATRIX"] == "1", "the scroll matrix runs only with VOICEMUX_SCROLL_MATRIX=1"
        )
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_ROW_ORACLE"] = "1"
        launch(redraw: "pipeline_every=\(seconds),pipeline_marks", scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        for motion in MatrixMotion.allCases {
            for speed in Self.matrixSpeeds {
                // Up into the history, a rest, back down toward the bottom, a rest: each move ends where the next
                // can move again.
                move(motion, speed: speed, upward: true)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
                move(motion, speed: speed, upward: false)
                RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            }
        }
        attachScreenshot("scroll-matrix")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard came up: a move read as a tap")
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let summary = report.split(separator: "\n").filter { $0.hasPrefix("rows ") }
        let frames = summary.first.map(String.init) ?? ""
        XCTAssertTrue(frames.hasPrefix("rows frames="), "no rows probe report:\n\(report)")
        let numbers = Self.fields(frames)
        XCTAssertGreaterThan(
            numbers["marked"] ?? 0, (numbers["frames"] ?? 0) / 2, "the rows probe read few marks: \(frames)"
        )
        XCTAssertGreaterThan(numbers["moving"] ?? 0, 0, "no frame while scrolling: \(frames)")
        let wrong = summary.dropFirst().filter { line in
            let counts = Self.fields(String(line))
            return (counts["moving"] ?? 0) + (counts["rest"] ?? 0) > 0
        }
        XCTAssertTrue(wrong.isEmpty, "frames on screen drew wrong rows:\n" + report)
    }

    /// One `motion` at `speed`, its finger moving down the pane to scroll `upward` into the history, or up it to scroll
    /// back down.
    @MainActor
    private func move(_ motion: MatrixMotion, speed: CGFloat, upward: Bool) {
        let length: CGFloat = motion == .swipe ? 0.2 : 0.45
        let from = upward ? 0.3 : 0.3 + length
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? from + length : 0.3))
        start.press(
            forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed),
            thenHoldForDuration: motion == .drag ? 0.3 : 0
        )
        guard motion == .caught else { return }
        // A short slow drag stops the coast where it is; a touch that hardly moves would be a tap, which raises the
        // keyboard.
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        let catchPoint = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        catchPoint.press(forDuration: 0.05, thenDragTo: catchPoint.withOffset(CGVector(dx: 0, dy: upward ? 24 : -24)),
                         withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// The `name=number` fields of a report line.
    private static func fields(_ line: String) -> [String: Int] {
        Dictionary(line.split(separator: " ").compactMap { field -> (String, Int)? in
            let parts = field.split(separator: "=")
            guard parts.count == 2, let number = Int(parts[1]) else { return nil }
            return (String(parts[0]), number)
        }, uniquingKeysWith: { first, _ in first })
    }
}
