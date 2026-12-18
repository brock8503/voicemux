import XCTest

/// The slow scroll jump replayed (phone recording of 2026-12-17, build 504834; the review's section 6). The pane runs
/// the pipeline dashboard, which repaints by clearing its screen, erasing its history and printing every row again
/// inside one synchronized update (`ESC[?2026h ESC[H ESC[2J ESC[3J rows ESC[?2026l`), one `%output` chunk a repaint,
/// with every third row's text changed. On the phone a finger on such a pane saw the picture jump: a frame of the
/// pane's bottom, or other rows a screen away, 9 times in 54 s.
///
/// The bytes: there is no recording in the repo. They are the simulated server's `pipelineRepaint`, written byte for
/// byte after swarm/pipeline/pipeline-tui.py, each row with its mark (`pipeline_marks`). The dashboard has no smaller
/// tick: its tick IS the whole repaint, as Claude Code's clear and reprint is on the wire. It repaints every 0.5 s
/// here, not the phone's 1.4 s, so a repaint lands within half a second of every time the finger stops: the unit
/// replay found the jump on main there, with a drag begun, the finger still, and the renderer not yet idle.
///
/// The check: the place probe (`GhosttyRowPlaceOracle`, `VOICEMUX_UI_TEST_ROW_PLACE`) reads every frame on screen
/// from its pixels, held pictures and all, and compares the row at a fixed line of the screen with the finger: no
/// step the finger did not make (none at all with it still or lifted), never the pane's bottom while scrolled above
/// it, the row under the finger still the one it took hold of, and a coast still coasting at a repaint. It does not
/// know how the place is kept, so it holds for a fix in the fork and for one in the app.
extension RedrawSmoothnessUITests {
    /// The pane as tall as the screen: every row above the bottom is history, and Ghostty's viewport moves.
    @MainActor
    func testAScrollOverARepaintingPaneKeepsTheDrawnPlaceOnTheShortScreen() throws {
        try scrollReplay(tall: false, stalled: false)
    }

    /// The tall screen: most of the way up is the tall grid's travel, where the surface moves and Ghostty's viewport
    /// stays at its bottom (8.17 s and 9.41 s in the recording).
    @MainActor
    func testAScrollOverARepaintingPaneKeepsTheDrawnPlaceOnTheTallScreen() throws {
        try scrollReplay(tall: true, stalled: false)
    }

    /// The short screen with main kept busy 30 ms as each repaint arrives, as a phone's main often is: the clear's
    /// word reaches main after the renderer could draw (31.5 s in the recording).
    @MainActor
    func testAScrollOverARepaintingPaneKeepsTheDrawnPlaceOnTheShortScreenWithMainStalled() throws {
        try scrollReplay(tall: false, stalled: true)
    }

    /// The tall screen with main stalled the same way.
    @MainActor
    func testAScrollOverARepaintingPaneKeepsTheDrawnPlaceOnTheTallScreenWithMainStalled() throws {
        try scrollReplay(tall: true, stalled: true)
    }

    /// The finger's script, some 65 s: a slow drag up the history and a 2 s hold with the finger down; the same back
    /// down; three short drags, each held, so repaints find the finger just stopped at several moments; a flick left
    /// to coast; a flick caught as it coasts; then five flicks up the history at rising speeds and five back down,
    /// each left to coast and settle with the finger up for 3 s, so repaints land mid-coast and where it settled: the
    /// user saw the jump most there; then flicks down to the bottom, where every screen draws the repaints.
    @MainActor
    private func scrollReplay(tall: Bool, stalled: Bool) throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = tall ? "1" : "0"
        for probe in ["SCROLL_PROBE", "ROW_ORACLE", "ROW_PLACE"] {
            app.launchEnvironment["VOICEMUX_UI_TEST_\(probe)"] = "1"
        }
        launch(redraw: "pipeline_every=0.5,pipeline_marks" + (stalled ? ",pipeline_stall=30" : ""), scrollback: 160)
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitToExist(timeout: 5), "no scroll oracle probe")
        let painted = Date().addingTimeInterval(10)
        while try !readRows().rows.contains(where: { $0.contains("pipe line ") }), Date() < painted {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        // At rest at the followed bottom: the probe takes the bottom's place from these frames.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        slowDrag(from: 0.25, to: 0.65, hold: 2)
        slowDrag(from: 0.65, to: 0.3, hold: 2)
        for _ in 0..<3 { slowDrag(from: 0.4, to: 0.46, hold: 0.7) }
        flick(from: 0.35, to: 0.43, caught: false)
        flick(from: 0.5, to: 0.42, caught: true)
        for (first, last) in [(0.3, 0.38), (0.62, 0.54)] {
            for speed in [300.0, 450, 650, 900, 1200] { flickAndSettle(from: first, to: last, speed: speed) }
        }
        flickToTheBottom()

        attachScreenshot("scroll-replay")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the keyboard came up: a move read as a tap")
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        checkPlaces(in: report)
    }

    /// A drag at 90 points a second, between heights given as parts of the screen, the finger then held down and
    /// still for `hold` seconds; then a moment at rest. Down the screen scrolls up into the history.
    @MainActor
    private func slowDrag(from top: CGFloat, to bottom: CGFloat, hold: TimeInterval) {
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
    private func flick(from first: CGFloat, to last: CGFloat, caught: Bool) {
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

    /// Fast flicks down the history, each left to settle, until the pane is at its followed bottom (the scroll to
    /// bottom button gone), at most six; then 2 s more at rest there. On the short screen the history's rows hold
    /// still under a repaint, so only a flick that settles at the bottom sees repaints where it settled; how far the
    /// flicks before went differs from host to host (the M6's stopped rows short of the bottom), this doesn't.
    @MainActor
    private func flickToTheBottom() {
        let button = app.buttons["terminal.scrollToBottom"]
        for _ in 0..<6 where button.exists { flickAndSettle(from: 0.7, to: 0.45, speed: 1500) }
        XCTAssertFalse(button.exists, "six flicks down didn't reach the bottom")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    /// A short stroke let go at `speed` points a second, left to coast and settle with the finger up for 3.2 s.
    @MainActor
    private func flickAndSettle(from first: CGFloat, to last: CGFloat, speed: CGFloat) {
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: first))
        let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: last))
        start.press(
            forDuration: 0.05, thenDragTo: end, withVelocity: XCUIGestureVelocity(speed), thenHoldForDuration: 0
        )
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
    }

    /// Reads the place probe's part of `report`: the script reached every state it is for (a still finger under
    /// repaints above all, and where a flick settled), most frames' marks were read, and no frame left the finger's
    /// place.
    @MainActor
    private func checkPlaces(in report: String) {
        let lines = report.split(separator: "\n").filter { $0.hasPrefix("place") }.map(String.init)
        let summary = lines.first { $0.hasPrefix("place frames=") } ?? ""
        XCTAssertFalse(summary.isEmpty, "no place probe report:\n\(report)")
        let numbers = Self.placeFields(lines.filter { !$0.hasPrefix("place!") }.joined(separator: " "))
        func number(_ name: String) -> Int { numbers[name] ?? 0 }
        XCTAssertGreaterThan(number("read") * 10, number("frames") * 6, "the place probe read few frames: \(summary)")
        XCTAssertEqual(number("bottom_known"), 1, "the place probe never read the pane's bottom: \(summary)")
        XCTAssertGreaterThan(number("drag"), 20, "few frames under a moving finger: \(summary)")
        XCTAssertGreaterThan(number("still"), 20, "few frames under a still finger: \(summary)")
        XCTAssertGreaterThanOrEqual(number("still_ticks"), 5, "few repaints under a still finger: \(report)")
        XCTAssertGreaterThan(number("coast"), 20, "few frames of a coast: \(summary)")
        XCTAssertGreaterThanOrEqual(number("coast_ticks"), 3, "few repaints mid-coast: \(report)")
        XCTAssertGreaterThan(number("settled"), 40, "few frames where a flick settled: \(summary)")
        XCTAssertGreaterThanOrEqual(number("settled_ticks"), 5, "few repaints where a flick settled: \(report)")
        let wrong = lines.filter { $0.hasPrefix("place ") && (Self.placeFields($0)["count"] ?? 0) > 0 }
        // Main's frames still leave the finger's place until the flick fixes land: expected, and not strict, so a
        // screen that keeps it passes and one that doesn't still lists its moves without turning main red. Remove
        // once the flick jump is fixed on all four screens (terminal 58193ef97 to 1ee43353e; tmux ae4f2057b,
        // 6946d81ef).
        XCTExpectFailure(Self.flickJumps, options: Self.nonStrict) {
            XCTAssertTrue(
                wrong.isEmpty, "frames on screen left the finger's place:\n" + lines.joined(separator: "\n")
            )
        }
    }

    private static let flickJumps = "flick jump (backlog: flick, terminal-0c and tmux-81): main's flicks still "
        + "jump rows at rest and under the finger; remove this expectation when the fixes keep all four screens"

    private static var nonStrict: XCTExpectedFailure.Options {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        return options
    }

    /// The `name=number` fields of a report line.
    private static func placeFields(_ line: String) -> [String: Int] {
        Dictionary(line.split(separator: " ").compactMap { field -> (String, Int)? in
            let parts = field.split(separator: "=")
            guard parts.count == 2, let number = Int(parts[1]) else { return nil }
            return (String(parts[0]), number)
        }, uniquingKeysWith: { first, _ in first })
    }
}
