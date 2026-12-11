import XCTest

/// The redraw-smoothness measurements: each scenario runs the simulated tmux server in one of its redraw modes
/// (`VOICEMUX_UI_TEST_TMUX_REDRAW`), drives the app through it, and records what the app's own instruments saw.
///
/// The instruments are DEBUG probes on the terminal: `terminal.log.events` (the log events the redraws count,
/// numbered), `terminal.pane.rows` (the focused pane's scroll state and top rows), `terminal.pane.document` (its
/// scroll view's geometry). `terminal.redraw.settle`, the held frame itself, is there while one is held; the rows
/// probe says so too, so one read samples both.
///
/// The baseline tests record each scenario's numbers, attached as text with screenshots, as the "before" for the
/// phases that change the redraws. They assert only that the scenario ran and the instruments could be read; the
/// targets are asserted by the tests those phases add.
final class RedrawSmoothnessUITests: VoiceMuxUITestCase {
    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }

    // MARK: Baselines

    /// Ink's reprint after a resize: turning the phone to landscape resizes the pane, and every line is cleared
    /// and printed again over 1.5 s.
    @MainActor
    func testBaselineReprintOnResize() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        let mark = try eventMark()
        let shown = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = sampleScreens(for: 4)
        let events = try readEventsAfterResize(since: mark)
        XCUIDevice.shared.orientation = .portrait
        record("ReprintOnResize", ([
            ("clientSize_sent", events.count("clientSize.sent")),
            ("pane_resized", events.count("pane.resized")),
        ] as Metrics) + settledMetrics(events) + sampleMetrics(samples, from: shown))
    }

    /// Ink's full clear (`ESC[3J`) while the user reads further up: the rows they were reading should stay put.
    @MainActor
    func testBaselineFullClearWhileScrolledUp() throws {
        launch(redraw: "clear_3j_after=16", scrollback: 600)
        try scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        let before = try readRows()
        XCTAssertGreaterThan(before.rowsAboveBottom, 0, "the swipe didn't scroll the pane up: \(before)")
        attachScreenshot("before-clear")

        let position = try waitForEvent("redraw.position", timeout: 30)
        let after = try readRows()
        attachScreenshot("after-clear")
        record("FullClearWhileScrolledUp", ([
            ("found", position["found"] ?? "?"),
            ("rows_moved", position["moved"] ?? "?"),
            ("regained", position["regained"] ?? "?"),
            ("after_ms", position["after_ms"] ?? "?"),
            ("rows_above_bottom_before", before.rowsAboveBottom),
            ("rows_above_bottom_after", after.rowsAboveBottom),
            ("top_before", before.rows.first ?? ""),
            ("top_after", after.rows.first ?? ""),
        ] as Metrics))
    }

    // MARK: Full clear

    /// Claude Code's full clear and reprint while the user is scrolled up two screens: the pane holds the scrolled-up
    /// picture over the reprint, puts the place back under it, found by its rows, and cuts the picture away. Only the
    /// place reaches the screen: the top rows after are the ones before, and every move of the viewport after the
    /// user's scroll (the search's looks too) is made with a frame held, which the surface counts.
    ///
    /// The probes aren't read across the clear: a read keeps the app's main thread busy for 100 ms or more, and a
    /// clear that reaches main late (`clearHopLimit`) holds nothing, by design.
    @MainActor
    func testAFullClearKeepsTheScrolledPlace() throws {
        launch(redraw: "clear_3j_after=\(Self.scrolledClearAfter)", scrollback: 600, settle: 0)
        // Marked before the swipes: the clear is logged as the controller scans tmux's output, before the pane shows
        // those lines, so on a slow runner it can come before a mark read after them.
        let mark = try eventMark()
        try scrollUpIntoHistory(screens: 2, maxSwipes: 6)
        let before = try readRows()
        XCTAssertGreaterThanOrEqual(
            before.rowsAboveBottom, 2 * before.length, "the swipes didn't scroll the pane up two screens: \(before)"
        )
        attachScreenshot("before-clear")
        // The busy pane's bottom line tells the time: leave main alone until just after the clear.
        let bottom = (before.rows.first.flatMap(Self.lineNumber) ?? 0) + before.rowsAboveBottom + before.length - 1
        let untilClear = Double(Self.scrolledClearBottomLine - bottom) / 10
        XCTAssertGreaterThan(untilClear, 1, "the clear came too soon after the swipes: \(before)")
        RunLoop.current.run(until: Date().addingTimeInterval(min(max(untilClear, 0), 20) + 0.5))

        var placeEvents = try readEvents(since: mark)
        let placeDeadline = Date().addingTimeInterval(30)
        while placeEvents.last("redraw.place") == nil, Date() < placeDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            placeEvents = try readEvents(since: mark)
        }
        let place = try XCTUnwrap(
            placeEvents.last("redraw.place"),
            "no redraw.place; before \(before), events since: \(placeEvents.map { "\($0.name) \($0.fields)" })"
        )
        let deadline = Date().addingTimeInterval(5)
        var after = try readRows()
        while after.isHeld, Date() < deadline { after = try readRows() }
        attachScreenshot("after-clear")
        let events = try readEvents(since: mark)
        let cleared = events.last("pane.cleared")
        record("FullClearKeepsTheScrolledPlace", ([
            ("cleared_held", cleared?["held"] ?? "?"),
            ("cleared_reason", cleared?["reason"] ?? "?"),
            ("cleared_late_ms", cleared?["late_ms"] ?? "?"),
            ("found", place["found"] ?? "?"),
            ("distance", place["distance"] ?? "?"),
            ("waited_ms", place["waited_ms"] ?? "?"),
            ("place_after_ms", place["after_ms"] ?? "?"),
            ("rows_above_bottom_before", before.rowsAboveBottom),
            ("rows_above_bottom_after", after.rowsAboveBottom),
            ("viewport_sets", after.offsetSets - before.offsetSets),
            ("unheld_viewport_sets", after.unheldOffsetSets - before.unheldOffsetSets),
            ("top_before", before.rows.first ?? ""),
            ("top_after", after.rows.first ?? ""),
        ] as Metrics) + settledMetrics(events))

        XCTAssertEqual(cleared?["held"], "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        XCTAssertEqual(place["found"], "true", "the place wasn't found: \(place.fields)")
        XCTAssertFalse(after.isHeld, "the frame was still held 5 s after the place: \(after)")
        XCTAssertEqual(after.rows, before.rows, "the pane isn't at the rows it showed (\(before), \(after))")
        XCTAssertGreaterThan(after.offsetSets, before.offsetSets, "nothing moved the viewport: \(before), \(after)")
        XCTAssertEqual(
            after.unheldOffsetSets, before.unheldOffsetSets,
            "the viewport moved with no frame held over it: \(before), \(after)"
        )
    }

    /// When `testAFullClearKeepsTheScrolledPlace`'s clear comes, in seconds after the attach: well after the launch
    /// and the swipes, which can take 10 s or more here.
    private static let scrolledClearAfter = 22
    /// The busy pane's bottom line then: 600 lines of scrollback, then a line every 100 ms.
    private static let scrolledClearBottomLine = 600 + 10 * scrolledClearAfter
    /// When the scrolled-up reconnect tests' connection drops, in seconds after the attach: after the swipes that
    /// reach the history, which take two with the tall screen on (the first stays in the tall grid's region), about
    /// 4 s each here. At 16 s the drop came and went while the second swipe was still being read.
    private static let scrolledDropAfter = 24

    /// Ink's full clear (`ESC[3J`) at the bottom, and its reprint over 1.5 s: the pane holds the frame it showed
    /// from the clear until the reprint is done, so no screen of the reprint shows.
    ///
    /// The held frame appearing within 100 ms of the clear can't be sampled through accessibility, which reads a
    /// few times a second; the log says it instead: the clear reached main within `clearHopLimit` and started a
    /// hold (`pane.cleared held=true late_ms=`), and that `clear` hold ended with output (`quiet`, or `cap` here:
    /// after the reprint the busy pane streams a line every 100 ms, under the quiet window, so the hold often runs
    /// to its cap). On screen, the top rows never go back (a reprint's screens start at its first line), and once
    /// the frame goes they are the reprint's last screen, in order.
    @MainActor
    func testFullClearAtTheBottomShowsOnlyTheFinalScreen() throws {
        // The clear comes 6 s after the attach, so the screen before it is sampled too: the launch alone can take
        // longer than 2 s here.
        launch(redraw: "clear_3j_after=6", scrollback: 600, settle: 0)
        let shown = Date()
        let (samples, bottomBefore) = sampleAcrossTheClear()
        let events = try readEvents()
        let after = try readRows()
        attachScreenshot("after-clear")

        let cleared = events.last("pane.cleared")
        let since = cleared?.number ?? .max
        let firstHeld = samples.firstIndex(where: \.isHeld)
        // The probe reads the terminal's rows (the model, on main), not the layer: the sample just before the first
        // held one can catch the reprint's first rows fed in the few milliseconds before main starts the hold, while
        // the layer still shows the frame from before the clear. It says nothing about the screen, so it is left out.
        let visible = samples.indices.filter { !samples[$0].isHeld && $0 != (firstHeld ?? 0) - 1 }
        let numbers = visible.compactMap { samples[$0].top.flatMap(Self.lineNumber) }
        let backwards = zip(numbers, numbers.dropFirst()).filter { $0.1 < $0.0 }
        let (topBefore, firstAfter, reprintToRelease) = Self.release(samples)
        record("FullClearAtTheBottom", ([
            ("bottom_at_gate", bottomBefore),
            ("cleared_held", cleared?["held"] ?? "?"),
            ("cleared_reason", cleared?["reason"] ?? "?"),
            ("cleared_late_ms", cleared?["late_ms"] ?? "?"),
            ("reprint_to_release_ms", reprintToRelease ?? -1),
            ("top_before", topBefore ?? -1),
            ("top_after_hold", firstAfter?.top ?? ""),
            ("tops_backwards", backwards.count),
            ("tops", samples.map { $0.isHeld ? "H" : $0.top.flatMap(Self.lineNumber).map(String.init) ?? "?" }
                .joined(separator: ",")),
            ("rows_after", after.rows.joined(separator: "|")),
        ] as Metrics) + settledMetrics(events.filter { $0.number >= since })
            + sampleMetrics(samples, from: shown))

        let held = try XCTUnwrap(cleared?["held"], "the clear wasn't seen: \(events.map(\.name))")
        XCTAssertEqual(held, "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        let late = try XCTUnwrap(cleared?["late_ms"].flatMap(Double.init), "no late_ms: \(cleared?.fields ?? [:])")
        XCTAssertLessThanOrEqual(late, 12, "the clear reached main late but held")
        let settled = try XCTUnwrap(
            events.first { $0.name == "redraw.settled" && $0.number > since },
            "no hold settled after the clear: \(events.map(\.name))"
        )
        XCTAssertEqual(settled["cause"], "clear")
        XCTAssertTrue(["quiet", "cap"].contains(settled["ended"]), "the clear's hold didn't end with output: \(settled.fields)")
        XCTAssertLessThan(Int(settled["duration_ms"] ?? "") ?? .max, 3000, "the hold outlasted its cap: \(settled.fields)")
        XCTAssertTrue(backwards.isEmpty, "the top row went back, a screen of the reprint showed: \(backwards)")
        XCTAssertTrue(samples.contains(where: \.isHeld), "no held frame was sampled")
        let afterTop = try XCTUnwrap(firstAfter?.top.flatMap(Self.lineNumber), "nothing sampled after the hold")
        let before = try XCTUnwrap(topBefore, "nothing was sampled before the clear")
        XCTAssertGreaterThanOrEqual(afterTop, before, "the screen after the hold isn't the reprint's last")
        let afterNumbers = after.rows.compactMap(Self.lineNumber)
        XCTAssertEqual(afterNumbers.count, after.rows.count, "rows that aren't the pane's lines: \(after.rows)")
        XCTAssertEqual(afterNumbers, afterNumbers.first.map { Array($0..<$0 + afterNumbers.count) },
                       "the top rows are out of order: \(after.rows)")
    }

    /// Ink's full clear and reprint inside one synchronized update (DEC 2026), with a spinner 12 times a second
    /// once the reprint is done, faster than the quiet window. The update's end says the reprint is done, so the
    /// held frame gives way to the live screen soon after it (`ended=synced`), not at the cap: within 300 ms of the
    /// update's last byte, as `redraw.settled`'s `from_sync_end_ms` measures it. Sampling, which reads a few times a
    /// second, records the same time to its resolution (`reprint_to_release_ms`).
    @MainActor
    func testASpinnerAfterASynchronizedReprintShowsTheLiveScreenSoon() throws {
        launch(redraw: "clear_3j_after=6,sync_block=1500,spinner_fps=12", scrollback: 600, settle: 0)
        let shown = Date()
        let (samples, bottomBefore) = sampleAcrossTheClear()
        let events = try readEvents()
        attachScreenshot("after-clear")
        let cleared = events.last("pane.cleared")
        let since = cleared?.number ?? .max
        let (topBefore, firstAfter, reprintToRelease) = Self.release(samples)
        let visible = samples.filter { !$0.isHeld }.compactMap { $0.top.flatMap(Self.lineNumber) }
        let backwards = zip(visible, visible.dropFirst()).filter { $0.1 < $0.0 }
        record("SpinnerAfterSynchronizedReprint", ([
            ("bottom_at_gate", bottomBefore),
            ("cleared_held", cleared?["held"] ?? "?"),
            ("cleared_late_ms", cleared?["late_ms"] ?? "?"),
            ("reprint_to_release_ms", reprintToRelease ?? -1),
            ("from_sync_end_ms", events.first { $0.name == "redraw.settled" && $0.number > since }?["from_sync_end_ms"]
                ?? "none"),
            ("top_before", topBefore ?? -1),
            ("top_after_hold", firstAfter?.top ?? ""),
            ("tops_backwards", backwards.count),
            ("tops", samples.map { $0.isHeld ? "H" : $0.top.flatMap(Self.lineNumber).map(String.init) ?? "?" }
                .joined(separator: ",")),
        ] as Metrics) + settledMetrics(events.filter { $0.number >= since })
            + sampleMetrics(samples, from: shown))

        XCTAssertEqual(cleared?["held"], "true", "the clear started no hold: \(cleared?.fields ?? [:])")
        let settled = try XCTUnwrap(
            events.first { $0.name == "redraw.settled" && $0.number > since },
            "no hold settled after the clear: \(events.map(\.name))"
        )
        XCTAssertEqual(settled["cause"], "clear")
        XCTAssertEqual(settled["ended"], "synced", "the hold didn't end with the update: \(settled.fields)")
        let release = try XCTUnwrap(settled["from_sync_end_ms"].flatMap(Int.init), "no release time: \(settled.fields)")
        XCTAssertLessThan(release, 300, "the held frame outlasted the reprint: \(settled.fields)")
        XCTAssertTrue(backwards.isEmpty, "the top row went back, a screen of the reprint showed: \(backwards)")
    }

    /// Samples the screen across `clear_3j_after=6`'s clear, and the busy pane's bottom line where sampling paused.
    /// Each read of a probe keeps the app's main thread busy for 100 ms or more, and a clear that reaches main later
    /// than `clearHopLimit` holds nothing, by design. The busy pane streams a line every 100 ms, so its bottom line
    /// tells the time: sample until about 1.6 s before the clear, leave main alone for 1.9 s over it, then sample
    /// the hold and what follows. A first read warms the accessibility tree up, which takes longest.
    @MainActor
    private func sampleAcrossTheClear() -> (samples: [Sample], bottomBefore: Int) {
        let probe = element("terminal.pane.rows")
        _ = probe.value
        var samples: [Sample] = []
        var bottomBefore = -1
        let gateDeadline = Date().addingTimeInterval(20)
        while Date() < gateDeadline {
            guard let rows = (probe.value as? String).flatMap(Rows.init) else { continue }
            samples.append(Sample(at: Date(), isHeld: rows.isHeld, top: rows.rows.first))
            bottomBefore = (rows.rows.first.flatMap(Self.lineNumber) ?? 0) + rows.length - 1
            if rows.isHeld || bottomBefore >= Self.clearBottomLine - 16 { break }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.9))
        return (samples + sampleScreens(for: 6), bottomBefore)
    }

    /// How a clear's hold let go, from samples across it: the top line before the clear, the first sample after the
    /// hold, and the time between the reprint's end and that sample. The reprint's end is the first held sample whose
    /// rows (the model's, which the hold doesn't stop) are back to the screen before the clear, the reprint's last
    /// screen; the time is to the sampling's resolution, a few tens of milliseconds.
    private static func release(_ samples: [Sample]) -> (topBefore: Int?, firstAfter: Sample?, milliseconds: Int?) {
        let lastHeld = samples.lastIndex(where: \.isHeld)
        let firstAfter = lastHeld.flatMap { held in samples[(held + 1)...].first { !$0.isHeld } }
        let topBefore = samples.prefix(while: { !$0.isHeld }).compactMap { $0.top.flatMap(Self.lineNumber) }.max()
        let reprintDone = topBefore.flatMap { before in
            samples.first { $0.isHeld && ($0.top.flatMap(Self.lineNumber) ?? 0) >= before }
        }
        let milliseconds = reprintDone.flatMap { done in
            firstAfter.map { Int($0.at.timeIntervalSince(done.at) * 1000) }
        }
        return (topBefore, firstAfter, milliseconds)
    }

    /// The busy pane's bottom line when `clear_3j_after=6` clears it: 600 lines of scrollback, then a line every
    /// 100 ms from soon after the attach.
    private static let clearBottomLine = 650

    /// The number of the simulated pane's line `row` shows (`pane 0 line 12`); nil for any other row.
    private static func lineNumber(_ row: String) -> Int? {
        guard let range = row.range(of: #"line (\d+)"#, options: .regularExpression) else { return nil }
        return Int(row[range].dropFirst("line ".count))
    }

    /// The keyboard up and down and the composer open and closed: none of these should resize tmux's client.
    @MainActor
    func testBaselineKeyboardAndComposer() throws {
        launch(redraw: "")
        var metrics: [(String, Any)] = []
        func step(_ name: String, _ action: () -> Void) throws {
            let mark = try eventMark()
            action()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let events = try readEvents(since: mark)
            metrics.append(("\(name)_clientSize_sent", events.count("clientSize.sent")))
            metrics.append(("\(name)_pane_resized", events.count("pane.resized")))
            metrics.append(("\(name)_redraw_settled", events.count("redraw.settled")))
            attachScreenshot(name)
        }
        try step("keyboard_up") { showKeyboard() }
        try step("keyboard_down") { hideKeyboard() }
        try step("composer_open") {
            let toggle = app.buttons["terminal.composer.toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
            XCTAssertTrue(app.textViews["terminal.composer.field"].waitForExistence(timeout: 5))
        }
        try step("composer_close") { closeComposer() }
        record("KeyboardAndComposer", metrics)
    }

    /// The phone turned to landscape and back: one client size each way, and no frame cut at the right edge.
    @MainActor
    func testBaselineRotation() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        var metrics: [(String, Any)] = []
        var width = try readDocument()["width"] ?? 0
        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            let mark = try eventMark()
            let turned = Date()
            XCUIDevice.shared.orientation = orientation
            let samples = sampleScreens(for: 4)
            let events = try readEvents(since: mark)
            let document = try readDocument()
            attachScreenshot(name)
            let turnedWidth = document["width"] ?? 0
            XCTAssertNotEqual(turnedWidth, width, "the pane's width didn't change for \(name)")
            width = turnedWidth
            metrics.append(("\(name)_pane_width", turnedWidth))
            metrics.append(("\(name)_clientSize_sent", events.count("clientSize.sent")))
            // One size per turn: a terminal first laid out with the old orientation's home indicator inset sent tmux
            // a size a row off, then the right one.
            XCTAssertEqual(events.count("clientSize.sent"), 1, "\(name) sent tmux more than one size")
            metrics.append(("\(name)_pane_resized", events.count("pane.resized")))
            metrics.append(("\(name)_clientSize_sizes", events.filter { $0.name == "clientSize.sent" }
                .map { "\($0.number):\($0.fields["cols"] ?? "?")x\($0.fields["rows"] ?? "?")" }.joined(separator: ",")))
            metrics += settledMetrics(events).map { ("\(name)_\($0.0)", $0.1) }
            metrics += sampleMetrics(samples, from: turned).map { ("\(name)_\($0.0)", $0.1) }
            metrics.append(("\(name)_surface_wider_than_pane", (document["surfaceWidth"] ?? 0) > (document["width"] ?? 0) + 1))
        }
        record("Rotation", metrics)
    }

    // MARK: Rotation

    /// Turning the phone resizes tmux's client, and tmux's reprint at the new width follows. The pane holds the
    /// frame it showed from the moment the app sends the new size (`clientSize.sent`), rather than from tmux's
    /// layout change a round trip later, so no screen between the two shows.
    ///
    /// The log says when the hold started: `redraw.settled`'s `from_send_ms` counts from the client size sent to
    /// the hold's start, 0 when the send started it. The hold ended with output (`quiet`, or `cap`), not for want
    /// of it. Once it has gone, the surface is no wider than the pane: the reprint is at the new width, so nothing
    /// is cut at the right edge. And no screen of the reprint showed: the pane's top row, sampled while no frame was
    /// held, changed at most once, from the screen before the rotation to the reprint's last. The pane's own resize
    /// at the layout change isn't counted as output, so the hold waits for the reprint rather than going quiet
    /// before it starts.
    @MainActor
    func testRotationHoldsTheOldFrameUntilTheReprint() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        var metrics: Metrics = []
        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            let mark = try eventMark()
            let turned = Date()
            XCUIDevice.shared.orientation = orientation
            let samples = sampleScreens(for: 4)
            let settled = try waitForEvent("redraw.settled", since: mark, timeout: 10)
            let events = try readEvents(since: mark)
            let document = try readDocument()
            attachScreenshot(name)
            metrics += [
                ("\(name)_clientSize_sent", events.count("clientSize.sent")),
                ("\(name)_pane_resized", events.count("pane.resized")),
                ("\(name)_from_send_ms", settled["from_send_ms"] ?? "?"),
                ("\(name)_events", events.map(\.name).joined(separator: ",")),
            ] as Metrics
            metrics += settledMetrics(events).map { ("\(name)_\($0.0)", $0.1) }
            metrics += sampleMetrics(samples, from: turned).map { ("\(name)_\($0.0)", $0.1) }

            XCTAssertGreaterThan(events.count("clientSize.sent"), 0, "no client size was sent for \(name)")
            XCTAssertEqual(settled["cause"], "resize", "\(name): \(settled.fields)")
            XCTAssertGreaterThan(Int(settled["outputs"] ?? "") ?? 0, 0, "\(name): the hold saw no reprint: \(settled.fields)")
            XCTAssertTrue(
                ["quiet", "cap"].contains(settled["ended"]), "\(name): the hold didn't end with output: \(settled.fields)"
            )
            let fromSend = try XCTUnwrap(
                settled["from_send_ms"].flatMap(Int.init), "\(name): the hold's start isn't known: \(settled.fields)"
            )
            XCTAssertLessThanOrEqual(fromSend, 0, "\(name): the hold started after the client size was sent")
            XCTAssertTrue(samples.contains(where: \.isHeld), "\(name): no held frame was sampled")
            let visible = samples.filter { !$0.isHeld }.compactMap(\.top)
            let changes = zip(visible, visible.dropFirst()).filter { $0.0 != $0.1 }.count
            XCTAssertLessThanOrEqual(changes, 1, "\(name): screens of the reprint showed: \(settled.fields)")
            let surfaceWidth = try XCTUnwrap(document["surfaceWidth"]), width = try XCTUnwrap(document["width"])
            XCTAssertLessThanOrEqual(surfaceWidth, width + 1, "\(name): the surface is cut at the right edge: \(document)")
        }
        record("RotationHold", metrics)
    }

    // MARK: Synchronized output

    /// A reprint inside one synchronized update (DEC mode 2026) 2.55 s long, after a rotation: the fork holds the pane's
    /// drawing until `TmuxSessionController.defaultRenderHoldTimeout` (2.5 s) and then ends that hold, and the pane
    /// holds its frame over the rest of the update (`pane.renderHoldTimedOut`). No screen between the one before the
    /// rotation and the reprint's last shows: the pane's top row, sampled while no frame was held, goes straight
    /// from the one to the other. The block is 2.55 s: past the render hold's 2.5 s, and inside the 3 s the block may
    /// freeze the pane in all (`GhosttyRedrawSettle.totalFreezeCap`), so the hold ends at quiet or at that cap.
    @MainActor
    func testALongSyncBlockShowsNoIntermediateScreen() throws {
        launch(redraw: "reprint_on_resize,sync_block=2550", scrollback: 600)
        let before = try readRows()
        let mark = try eventMark()
        let turned = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = [Sample(at: turned, isHeld: before.isHeld, top: before.rows.first)] + sampleScreens(for: 6)
        let events = try readEvents(since: mark)
        attachScreenshot("landscape")
        let timedOut = events.last("pane.renderHoldTimedOut")
        let screens = Self.screens(samples)
        let intermediate = max(0, screens.count - 2)
        record("LongSyncBlock", ([
            ("timed_out_held", timedOut?["held"] ?? "none"),
            ("timed_out_reason", timedOut?["reason"] ?? "none"),
            ("intermediate_screens", intermediate),
            ("screens", screens.compactMap(Self.lineNumber).map(String.init).joined(separator: ",")),
            ("tops", samples.map { $0.isHeld ? "H" : $0.top.flatMap(Self.lineNumber).map(String.init) ?? "?" }
                .joined(separator: ",")),
            ("events", events.map(\.name).joined(separator: ",")),
        ] as Metrics) + settledMetrics(events) + sampleMetrics(samples, from: turned))

        // Sampling misses a short gap, so the log says it too: the hold outlasted the update, ending once the
        // reprint's output had stopped, not at a cap while it still streamed.
        let held = try XCTUnwrap(timedOut?["held"], "the render hold didn't time out: \(events.map(\.name))")
        XCTAssertEqual(held, "true", "the timeout held no frame: \(timedOut?.fields ?? [:])")
        let settled = try XCTUnwrap(events.last("redraw.settled"), "no hold settled: \(events.map(\.name))")
        // The block's end and the quiet window after it land within a few frames of the 3 s total freeze cap, so the
        // hold ends at either: the cap is the bound this holds to, and it is not cut short of the update's end.
        XCTAssertTrue(["quiet", "cap"].contains(settled["ended"]), "the hold ended early: \(settled.fields)")
        let heldMs = try XCTUnwrap(settled["duration_ms"].flatMap(Double.init), "\(settled.fields)")
        XCTAssertGreaterThan(heldMs, 2500, "the hold ended before the render hold's timeout: \(settled.fields)")
        XCTAssertLessThanOrEqual(heldMs, 3150, "the freeze outlasted the 3 s total cap: \(settled.fields)")
        XCTAssertTrue(samples.contains(where: \.isHeld), "no held frame was sampled")
        XCTAssertEqual(intermediate, 0, "screens of the reprint showed: \(screens)")
        XCTAssertFalse(samples.last?.isHeld ?? true, "the frame was still held 6 s after the rotation")
    }

    /// A rotation under Claude Code: every frame, its spinner's included, is a synchronized update, and the reprint
    /// (cleared and printed again inside one, 1.5 s long) waits a moment after tmux's new size, while the spinner
    /// goes on drawing at the old size. Those spinner updates aren't the reprint, so the hold over the rotation
    /// waits for the update with the reprint's clear in it, and ends soon after that one (`ended=synced`). No screen
    /// between the one before the rotation and the reprint's last shows.
    @MainActor
    func testARotationUnderASynchronizedSpinnerHoldsUntilTheReprintsUpdateEnds() throws {
        launch(redraw: "reprint_on_resize,sync_block=1500,spinner_fps=12,spinner_sync", scrollback: 600)
        let before = try readRows()
        let mark = try eventMark()
        let turned = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = [Sample(at: turned, isHeld: before.isHeld, top: before.rows.first)] + sampleScreens(for: 5)
        let settled = try waitForEvent("redraw.settled", since: mark, timeout: 10)
        let events = try readEvents(since: mark)
        attachScreenshot("landscape")
        let screens = Self.screens(samples)
        let intermediate = max(0, screens.count - 2)
        record("RotationUnderSynchronizedSpinner", ([
            ("intermediate_screens", intermediate),
            ("screens", screens.map { Self.lineNumber($0).map(String.init) ?? "?" }.joined(separator: ",")),
            ("from_sync_end_ms", settled["from_sync_end_ms"] ?? "none"),
            ("tops", samples.map { $0.isHeld ? "H" : $0.top.flatMap(Self.lineNumber).map(String.init) ?? "?" }
                .joined(separator: ",")),
            ("events", events.map(\.name).joined(separator: ",")),
        ] as Metrics) + settledMetrics(events) + sampleMetrics(samples, from: turned))

        XCTAssertEqual(settled["cause"], "resize", "\(settled.fields)")
        XCTAssertEqual(settled["ended"], "synced", "the hold didn't end with the reprint's update: \(settled.fields)")
        // The reprint's update alone is 1.5 s long.
        XCTAssertGreaterThanOrEqual(
            Int(settled["duration_ms"] ?? "") ?? 0, 1500, "the hold ended before the reprint: \(settled.fields)"
        )
        XCTAssertTrue(samples.contains(where: \.isHeld), "no held frame was sampled")
        XCTAssertEqual(intermediate, 0, "screens of the reprint showed: \(screens)")
    }

    /// The pane's top rows sampled while no frame was held, each run of the same row once: the screen before a
    /// redraw, any screens it passed through (a blank one, just cleared, among them), and its last.
    private static func screens(_ samples: [Sample]) -> [String] {
        let visible = samples.filter { !$0.isHeld }.map { $0.top ?? "" }
        return zip(visible.indices, visible).filter { $0.0 == 0 || visible[$0.0 - 1] != $0.1 }.map(\.1)
    }

    /// Showing both panes of a zoomed window, zooming back in, and switching to the other pane while zoomed: the
    /// arriving pane should show no screen between its old one and its settled one. Zoom goes through the
    /// navigation menu's Zoom and Unzoom, a control that works on the simulator, where a pinch doesn't zoom in.
    @MainActor
    func testBaselineZoomAndPaneSwitch() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "reprint_on_resize", scrollback: 300, panes: [0, 1])
        var metrics: [(String, Any)] = []
        var document = try readDocument()
        @discardableResult
        func step(_ name: String, _ action: () -> Void) throws -> (before: [String: Double], after: [String: Double]) {
            let before = document
            let mark = try eventMark()
            let started = Date()
            action()
            let samples = sampleScreens(for: 4)
            let events = try readEvents(since: mark)
            document = try readDocument()
            attachScreenshot(name)
            metrics.append(("\(name)_clientSize_sent", events.count("clientSize.sent")))
            metrics.append(("\(name)_pane_resized", events.count("pane.resized")))
            metrics.append(("\(name)_pane_width", document["width"] ?? 0))
            metrics += settledMetrics(events).map { ("\(name)_\($0.0)", $0.1) }
            metrics += sampleMetrics(samples, from: started).map { ("\(name)_\($0.0)", $0.1) }
            return (before, document)
        }
        let out = try step("zoom_out") { togglePaneZoom(at: 0) }
        XCTAssertLessThan(out.after["width"] ?? 0, (out.before["width"] ?? 0) - 1, "unzooming didn't narrow the pane")
        let zoomedIn = try step("zoom_in") { togglePaneZoom(at: 0) }
        XCTAssertGreaterThan(
            zoomedIn.after["width"] ?? 0, (zoomedIn.before["width"] ?? 0) + 1, "zooming didn't widen the pane"
        )
        let switched = try step("pane_switch") { goToPane(at: 1) }
        XCTAssertEqual(
            switched.after["width"] ?? 0, switched.before["width"] ?? 0, accuracy: 1, "the switch left the zoom"
        )
        record("ZoomAndPaneSwitch", metrics)
        XCTAssertEqual(currentPaneIndex(), 1, "the switch didn't make pane 1 current")
    }

    /// Times pane and window switches, for re-measuring the switch's phases. Off unless `VOICEMUX_MEAS=1` reaches
    /// the test runner (`TEST_RUNNER_VOICEMUX_MEAS=1 xcodebuild ...`), as the soaks are. `VOICEMUX_MEAS_KIND` is
    /// `split` (a zoomed window's two panes) or `windows` (two one-pane windows); `VOICEMUX_MEAS_VIA` is `menu` or
    /// `swipe`; `VOICEMUX_MEAS_NETWORK`, `_COUNT` and `_REDRAW` set the simulated link, the switches and the panes'
    /// programs; `_SAMPLE` and `_PAUSE`, the seconds each switch's screens are read for and the pause after (3, 1.5).
    /// Each switch prints a `SWITCHMEAS` line: the tap, when the arriving pane first showed, the holds the app logged
    /// for it (`redraw.settled`), each with whose frame it showed, and the top row of the first screen shown after
    /// the held frame (`shown_top`, or the first sample, `early:`, when none caught the frame) and how many of its
    /// rows have anything on them (`shown_filled`).
    @MainActor
    func testMeasureSwitchTimes() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["VOICEMUX_MEAS"] == "1", "the switch measurement runs only with VOICEMUX_MEAS=1")
        let kind = env["VOICEMUX_MEAS_KIND"] ?? "split"
        let via = env["VOICEMUX_MEAS_VIA"] ?? "menu"
        let count = Int(env["VOICEMUX_MEAS_COUNT"] ?? "8") ?? 8
        let sampleSeconds = Double(env["VOICEMUX_MEAS_SAMPLE"] ?? "") ?? 3
        let pauseSeconds = Double(env["VOICEMUX_MEAS_PAUSE"] ?? "") ?? 1.5
        if let network = env["VOICEMUX_MEAS_NETWORK"], !network.isEmpty {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = network
        }
        let redraw = env["VOICEMUX_MEAS_REDRAW"] ?? "ink_live=12,ink_fps=20,ink_stream=4,reprint_on_resize"
        if kind == "split" {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
            launch(redraw: redraw, scrollback: 300, panes: [0, 1])
        } else {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
                #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":1,"name":"window-1","panes":[1]}]"#
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = redraw
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "300"
            launchSeededSimulatorTerminal()
            hideKeyboard()
            XCTAssertTrue(terminal.waitForExistence(timeout: 10))
            RunLoop.current.run(until: Date().addingTimeInterval(4))
        }
        for index in 0..<count {
            let target = (index + 1) % 2
            let mark = try eventMark()
            let beforeTop = (element("terminal.pane.rows").value as? String).flatMap(Rows.init)?.rows.first
            var tapped = Date()
            switch (kind, via) {
            case ("split", _):
                app.buttons["terminal.navigation"].tap()
                let window = app.buttons["terminal.navigation.window.window-0"]
                XCTAssertTrue(window.waitForExistence(timeout: 3))
                window.tap()
                let pane = app.buttons.matching(NSPredicate(
                    format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND identifier ENDSWITH '.connect'"
                )).element(boundBy: target)
                XCTAssertTrue(pane.waitForExistence(timeout: 3))
                tapped = Date()
                pane.tap()
            case (_, "swipe"):
                tapped = Date()
                if target == 1 { terminal.swipeLeft(velocity: .fast) } else { terminal.swipeRight(velocity: .fast) }
            default:
                app.buttons["terminal.navigation"].tap()
                let connect = app.buttons["terminal.navigation.window.window-\(target).connect"]
                XCTAssertTrue(connect.waitForExistence(timeout: 3))
                tapped = Date()
                connect.tap()
            }
            let tapReturned = Date()
            let samples = sampleScreens(for: sampleSeconds)
            let events = try readEvents(since: mark)
            func ms(_ date: Date?) -> String { date.map { "\(Int($0.timeIntervalSince(tapped) * 1000))" } ?? "none" }
            let firstHeld = samples.first(where: \.isHeld)?.at
            let lastHeld = samples.last(where: \.isHeld)?.at
            let firstNew = samples.first { !$0.isHeld && $0.top != beforeTop }?.at
            // The first screen shown after the held frame; when no sample caught the frame (the hold ended before the
            // tap call returned), the first sample, marked `early:`.
            let shownSample = samples.firstIndex(where: \.isHeld).map { samples[$0...].first { !$0.isHeld } }
                ?? samples.first
            let early = samples.contains(where: \.isHeld) ? "" : "early:"
            let shownTop = shownSample.map { early + ($0.top ?? "none") } ?? "none"
            let shownFilled = shownSample.map { "\($0.filled)/\($0.length)" } ?? "none"
            let settled = events.filter { $0.name == "redraw.settled" }.map {
                "\($0["cause"] ?? "?")/\($0["ended"] ?? "?")/\($0["duration_ms"] ?? "?")/first=\($0["first_output_ms"] ?? "?")/send=\($0["from_send_ms"] ?? "?")/frame=\($0["frame"] ?? "?")"
            }.joined(separator: ",")
            let fit = events.filter { $0.name.hasPrefix("fit.") }.map { "\($0.name):\($0["reason"] ?? "")" }.joined(separator: ",")
            print(
                "SWITCHMEAS kind=\(kind) via=\(via) i=\(index) tap=\(String(format: "%.3f", tapped.timeIntervalSince1970)) "
                    + "tapcall=\(ms(tapReturned)) held_first=\(ms(firstHeld)) held_last=\(ms(lastHeld)) new_shown=\(ms(firstNew)) "
                    + "samples=\(samples.count) resized=\(events.count("pane.resized")) size_sent=\(events.count("clientSize.sent")) "
                    + "settled=[\(settled)] fit=[\(fit)] shown_top=\(shownTop.replacingOccurrences(of: " ", with: "_"))"
                    + " shown_filled=\(shownFilled)"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(pauseSeconds))
        }
    }

    /// A switch to a window of one pane, which already has the size it shows at: nothing is held over it, since no
    /// resize or reprint is coming, and every screen shown is one pane's rows or the other's, never a held frame or
    /// a blank pane. A hold there showed the pane left's frame, or a black one, for up to its cap.
    @MainActor
    func testASwitchToAWindowOfOnePaneAtItsSizeHoldsNothing() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":1,"name":"window-1","panes":[1]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "300"
        launchSeededSimulatorTerminal()
        hideKeyboard()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        let mark = try eventMark()
        app.buttons["terminal.navigation"].tap()
        let connect = app.buttons["terminal.navigation.window.window-1.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 3), "no window-1 in the menu")
        connect.tap()
        let samples = sampleScreens(for: 2)
        let tops = samples.compactMap(\.top)
        XCTAssertFalse(samples.contains(where: \.isHeld), "a frame was held over the switch")
        XCTAssertTrue(tops.allSatisfy { $0.contains("pane 0") || $0.contains("pane 1") }, "a screen of neither pane: \(tops)")
        XCTAssertTrue(tops.last?.contains("pane 1") == true, "the switch didn't show window-1's pane: \(tops.last ?? "none")")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let switchHolds = try readEvents(since: mark).filter { $0.name == "redraw.settled" && $0["cause"] == "pane_switch" }
        XCTAssertTrue(switchHolds.isEmpty, "the switch held a frame: \(switchHolds)")
    }

    /// A switch between the panes of a zoomed window on the tall screen, from a pane whose rows travel: the switch's
    /// hold shows the pane left's frame where that pane showed it, its bottom rows in the window. The held frame (the
    /// whole tall surface) was placed at the arriving pane's travel, none under the hold, so it showed the pane left's
    /// rows from the tall grid's top, about 37 rows too high, then the arriving pane's bottom (build 33).
    @MainActor
    func testASwitchHoldsThePaneLeftsFrameWhereItShowedIt() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        // Claude Code in each pane, which draws its box again 1.5 s after tmux widens the pane for the switch: the
        // hold over the arriving pane waits for that.
        launch(redraw: "ink_box=1500", scrollback: 200, panes: [0, 1])
        _ = try waitForEvent("pane.resized", where: { $0["tall"] == "true" }, timeout: 15)
        for (from, to) in [(0, 1), (1, 0)] {
            let before = try waitForStillDocument()
            let travel = try XCTUnwrap(before["travel"], "pane \(from): no travel in \(before)")
            XCTAssertGreaterThan(travel, 0, "pane \(from)'s rows don't travel: \(before)")
            let shownTop = (before["surfaceY"] ?? 0) - (before["offsetY"] ?? 0)
            let mark = try eventMark()
            goToPane(at: to)
            var heldTops: [Double] = []
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                guard let document = try? readDocument(), let held = document["heldY"] else { continue }
                if held != -1 { heldTops.append(held) }
                if heldTops.count > 0, held == -1 { break }
            }
            _ = try waitForEvent(
                "redraw.settled", since: mark, where: { $0["cause"] == "pane_switch" && $0["frame"] == "leaving" },
                timeout: 10
            )
            XCTAssertFalse(heldTops.isEmpty, "\(from) to \(to): no held frame was sampled")
            let misplaced = heldTops.filter { abs($0 - shownTop) > 0.5 }
            XCTAssertEqual(misplaced, [], "\(from) to \(to): the held frame isn't where pane \(from) showed it "
                + "(\(shownTop) pt in the pane, travel \(travel)): \(heldTops)")
            RunLoop.current.run(until: Date().addingTimeInterval(2))
        }
    }

    /// A first switch to the hidden pane of a zoomed window whose shell is at its prompt: tmux widens the pane for the
    /// switch, and a shell doesn't reprint for that, so no hold over the pane waits for a reprint: the switch's ends
    /// once the pane has the size (`sized`), about a round trip after the tap, and none lasts 300 ms. The switch's
    /// hold waited a second for a reprint that never came, on a phone.
    @MainActor
    func testASwitchToAShellsHiddenPaneEndsItsHoldsQuickly() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "", panes: [0, 1])
        let mark = try eventMark()
        goToPane(at: 1)
        _ = try waitForEvent("redraw.settled", since: mark, where: { $0["pane"] == "1" }, timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let events = try readEvents(since: mark)
        XCTAssertTrue(
            events.contains { $0.name == "pane.resized" && $0["pane"] == "1" }, "tmux didn't widen the pane for the switch"
        )
        let holds = events.filter { $0.name == "redraw.settled" && $0["pane"] == "1" }
        XCTAssertTrue(
            holds.contains { $0["cause"] == "pane_switch" }, "the switch tmux resized the pane for held nothing"
        )
        for hold in holds {
            if hold["cause"] == "pane_switch" { XCTAssertEqual(hold["ended"], "sized", "\(hold)") }
            let duration = Int(hold["duration_ms"] ?? "") ?? .max
            XCTAssertLessThan(
                duration, 300,
                "a \(hold["cause"] ?? "?") hold over the pane ended \(hold["ended"] ?? "?") after \(duration) ms"
            )
        }
    }

    /// A switch back to the hidden pane of a zoomed window whose program runs full screen, on its alternate screen:
    /// the switch's hold shows that pane's own screen as it hid, its program's, while the program reprints at the
    /// width tmux gives it back, not the pane left's. The hold showed the other pane's screen (or, more than a second
    /// after the pane hid, nothing of its own was kept).
    @MainActor
    func testASwitchBackToAFullScreenPaneHoldsItsOwnScreen() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "alt=editor", panes: [0, 1])
        goToPane(at: 1)
        // Past the second a hidden pane's frame is kept for any switch.
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        let mark = try eventMark()
        goToPane(at: 0)
        _ = try waitForEvent(
            "redraw.settled", since: mark, where: { $0["pane"] == "0" && $0["cause"] == "pane_switch" }, timeout: 10
        )
        let holds = try readEvents(since: mark).filter { $0.name == "redraw.settled" && $0["cause"] == "pane_switch" }
        XCTAssertEqual(holds.map { $0["frame"] ?? "none" }, ["kept"], "the switch held another screen: \(holds)")
        XCTAssertEqual(currentPaneIndex(), 0, "the switch didn't make pane 0 current")
    }

    /// A switch back to a full-screen program's pane that draws without pause (10 frames a second): the switch's hold
    /// ends at the program's repaint for the size tmux gives the pane back, not at its 2 s cap, and the first screen
    /// shown after it is the repaint. The hold waited for output to go quiet, which never came.
    @MainActor
    func testASwitchBackToAFullScreenPaneEndsItsHoldAtTheRepaint() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "alt=editor", panes: [0, 1])
        goToPane(at: 1)
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        let mark = try eventMark()
        goToPane(at: 0)
        let samples = sampleScreens(for: 1.5)
        let hold = try waitForEvent(
            "redraw.settled", since: mark, where: { $0["pane"] == "0" && $0["cause"] == "pane_switch" }, timeout: 10
        )
        XCTAssertEqual(hold["ended"], "repainted", "\(hold)")
        XCTAssertLessThan(Int(hold["duration_ms"] ?? "") ?? .max, 600, "\(hold)")
        // After the held frame, if a sample caught it.
        let afterHold = samples.firstIndex(where: \.isHeld).map { samples[$0...] } ?? samples[...]
        let firstShown = afterHold.first { !$0.isHeld }
        XCTAssertEqual(
            firstShown?.top?.hasPrefix("pane 0 alternate row 1"), true,
            "the first screen after the hold wasn't the repaint: \(firstShown?.top ?? "none")"
        )
    }

    /// A Go to on the hidden pane of another, zoomed window shows that pane and no other: the window's active pane
    /// before it never shows on the way. The app selected the window first and its pane after, so tmux showed the
    /// window with its old active pane, under its own hold, a round trip before the chosen one.
    @MainActor
    func testAGoToAnotherWindowsHiddenPaneNeverShowsItsActivePane() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":1,"name":"window-1","panes":[1,2]}]"#
        launchSeededSimulatorTerminal()
        hideKeyboard()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        let mark = try eventMark()
        goToPane(at: 1, in: "window-1")
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        let shown = try readEvents(since: mark).filter { $0.name == "pane.switched" }.compactMap { $0["to"] }
        XCTAssertEqual(shown, ["2"], "the Go to showed panes \(shown) on its way to pane 2")
    }

    /// A switch to the hidden pane of a zoomed window, whose program draws its rows as wide as the pane and draws them
    /// again 800 ms after tmux gives it a new width, as pi did on a phone. The hidden pane keeps its split
    /// width, and the switch makes tmux widen it just before it shows: it used to show its rows at the split width,
    /// half the screen, from 120 ms after the switch until its program drew again. Every screen of the pane shown
    /// unheld after the switch has its rows as wide as the window, the first one included.
    @MainActor
    func testASwitchToAHiddenPaneShowsNoRowsAtItsSplitWidth() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "rulers=800", panes: [0, 1])
        func ruler(_ row: String?) -> Int { row?.filter { $0 == "=" }.count ?? 0 }
        let before = try readRows()
        let width = ruler(before.rows.first)
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rulers: \(before)")

        goToPane(at: 1)
        let switched = Date()
        let samples = sampleScreens(for: 1.5)
        attachScreenshot("after-switch")
        let log = samples.map {
            "\(Int($0.at.timeIntervalSince(switched) * 1000)) ms \($0.isHeld ? "held" : "shown") \(ruler($0.top))"
        }
        let attachment = XCTAttachment(string: log.joined(separator: "\n"))
        attachment.name = "rows-after-switch"
        attachment.lifetime = .keepAlways
        add(attachment)
        let shown = samples.filter { !$0.isHeld }.map { ruler($0.top) }
        XCTAssertEqual(shown.filter { $0 != width }, [], "the pane showed rows not \(width) wide: \(log)")
        XCTAssertEqual(currentPaneIndex(), 1, "the switch didn't make pane 1 current")
    }

    /// Switches to the hidden pane of a zoomed window running Claude Code, and back, over a link 300 ms each way, as a
    /// phone's over a VPN. The app shows the pane at once, but tmux's answer (the pane's new width) comes a round trip
    /// later, and Ink draws its screen again for the width soon after that. The switch's hold ended on quiet before the
    /// width came, showing the rows Ink wrapped at the split width, short of the right edge, for most of a second.
    /// The way back, the window's growing taller at the start (a new height, which Ink draws nothing for) had taught
    /// the pane that its program never reprints, so its hold didn't wait at all. Every screen shown unheld after
    /// either switch has its rows as wide as the window, the first one included.
    @MainActor
    func testASwitchToAHiddenInkPaneOverASlowLinkShowsItsRowsOnlyAtTheNewWidth() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "latency=300-300"
        launch(redraw: "ink_box=30", panes: [0, 1])
        func rowWidth(_ row: String?) -> Int { row.map { $0.trimmingCharacters(in: .whitespaces).count } ?? 0 }
        let before = try readRows()
        let width = rowWidth(before.rows.first)
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rows: \(before)")

        for index in [1, 0] {
            goToPane(at: index)
            let switched = Date()
            let samples = sampleScreens(for: 2.5)
            attachScreenshot("after-switch-to-\(index)")
            let log = samples.map {
                "\(Int($0.at.timeIntervalSince(switched) * 1000)) ms \($0.isHeld ? "held" : "shown") \(rowWidth($0.top))"
            }
            let attachment = XCTAttachment(string: log.joined(separator: "\n"))
            attachment.name = "rows-after-switch-to-\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let shown = samples.filter { !$0.isHeld }.map { rowWidth($0.top) }
            XCTAssertFalse(shown.isEmpty, "pane \(index) never showed unheld: \(log)")
            XCTAssertEqual(shown.filter { $0 != width }, [], "pane \(index) showed rows not \(width) wide: \(log)")
            XCTAssertEqual(currentPaneIndex(), index, "the switch didn't make pane \(index) current")
        }
    }

    /// Build 33 on a phone: tmux pauses a pane it widens for a switch, and the client recaptures it, which took 750 ms
    /// there. Until tmux continues the pane, Ink's reprint at the new width can't come as output, only in the
    /// recapture. The switch's hold didn't wait for it: the first switches ended `no_output`, which taught the pane
    /// that Claude Code never reprints, and later ones ended on quiet at 120 ms, showing Ink's rows at the split width
    /// until the recapture came. Over four switches, every screen shown unheld has its rows as wide as the window.
    @MainActor
    func testSwitchesToAnInkPaneWhoseRecaptureIsSlowShowItsRowsOnlyAtTheNewWidth() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "latency=300-300"
        launch(redraw: "ink_box=30,recapture_delay=750", panes: [0, 1])
        func rowWidth(_ row: String?) -> Int { row.map { $0.trimmingCharacters(in: .whitespaces).count } ?? 0 }
        let width = rowWidth(try readRows().rows.first)
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rows")

        var narrow: [String] = []
        for (step, index) in [1, 0, 1, 0].enumerated() {
            let mark = try eventMark()
            goToPane(at: index)
            let switched = Date()
            let samples = sampleScreens(for: 2.5)
            let settled = try readEvents(since: mark).filter { $0.name == "redraw.settled" }.map {
                "\($0["cause"] ?? "?")/\($0["ended"] ?? "?")/\($0["duration_ms"] ?? "?")"
            }
            let log = samples.map {
                "\(Int($0.at.timeIntervalSince(switched) * 1000)) ms \($0.isHeld ? "held" : "shown") \(rowWidth($0.top))"
            }
            let attachment = XCTAttachment(string: (settled + log).joined(separator: "\n"))
            attachment.name = "rows-after-switch-\(step)-to-\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let shown = samples.filter { !$0.isHeld }.map { rowWidth($0.top) }
            XCTAssertFalse(shown.isEmpty, "switch \(step) never showed pane \(index) unheld")
            let wrong = shown.filter { $0 != width }
            if !wrong.isEmpty { narrow.append("switch \(step) to \(index) \(settled): \(wrong.count) narrow, first \(wrong[0])") }
            XCTAssertEqual(currentPaneIndex(), index, "the switch didn't make pane \(index) current")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertEqual(narrow, [], "screens shown unheld with rows not \(width) wide")
    }

    /// tmux 3.8 moves a zoom with `select-pane -Z` by unzooming the window, selecting the pane and zooming it again,
    /// all in one write: a switch drew the window split, both panes side by side, for a frame. Main hears only the
    /// zoomed window on its new pane, so no switch sizes the client for a split or calls the window unzoomed.
    @MainActor
    func testSwitchesBetweenZoomedPanesNeverShowTheWindowSplit() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        launch(redraw: "ink_box=30", panes: [0, 1])
        var split: [String] = []
        for (step, index) in [1, 0, 1, 0].enumerated() {
            let mark = try eventMark()
            goToPane(at: index)
            _ = try waitForEvent("redraw.settled", since: mark, timeout: 10)
            XCTAssertEqual(currentPaneIndex(), index, "the switch didn't make pane \(index) current")
            let events = try readEvents(since: mark)
            let switched = events.filter { $0.name == "pane.switched" }.map { "zoomed=\($0["zoomed"] ?? "?")" }
            let policies = events.filter { $0.name == "clientSize.policy" }.map { "split=\($0["split"] ?? "?")" }
            let attachment = XCTAttachment(string: (switched + policies).joined(separator: "\n"))
            attachment.name = "switch-\(step)-to-\(index)"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertEqual(switched.count, 1, "switch \(step) logged \(switched.count) pane switches")
            let shownSplit = switched.filter { $0 != "zoomed=true" } + policies.filter { $0 != "split=0" }
            if !shownSplit.isEmpty { split.append("switch \(step) to \(index): \(shownSplit)") }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertEqual(split, [], "switches that showed the window split")
    }

    /// A session whose window was zoomed when last seen attaches at the zoomed pane's tall size. It was attached at
    /// the rows shown, as for a split window, and sent the tall size once tmux said zoomed: tmux resized the shown
    /// pane and the client paused it to recapture it, which the pane settled after. No policy goes by a split, and
    /// the attach sends no size for the zoom.
    @MainActor
    func testASessionLastSeenZoomedAttachesTallWithoutARecapture() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT"] = "0"
        // tmux kept the zoom an earlier client made.
        launch(redraw: "client_pause", panes: [0, 1], zoomed: true)
        let events = try readEvents()
        let attach = attachSummary(events)
        let attachment = XCTAttachment(string: attach.joined(separator: "\n"))
        attachment.name = "attach"
        attachment.lifetime = .keepAlways
        add(attachment)
        // The screen's first measurement can come before its bars and change once, which sends a size of its own.
        let policies = events.filter { $0.name == "clientSize.policy" }
        XCTAssertFalse(policies.isEmpty, "no size policy: \(attach)")
        XCTAssertEqual(policies.filter { $0["split"] != "0" }.count, 0, "the attach went by a split: \(attach)")
        XCTAssertLessThanOrEqual(
            events.filter { $0.name == "clientSize.sent" }.count, 1, "the zoom sent the tall size after the attach: \(attach)"
        )
    }

    /// A session last seen zoomed whose window is now split attaches tall and goes to the rows shown once tmux
    /// says split: one size more, as a window last seen split and now zoomed had before.
    @MainActor
    func testASessionLastSeenZoomedButNowSplitTakesTheRowsShownOnce() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REMEMBERED_SPLIT"] = "0"
        launch(redraw: "client_pause", panes: [0, 1])
        let events = try readEvents()
        let attach = attachSummary(events)
        let attachment = XCTAttachment(string: attach.joined(separator: "\n"))
        attachment.name = "attach"
        attachment.lifetime = .keepAlways
        add(attachment)
        let policies = events.filter { $0.name == "clientSize.policy" }.map { "split=\($0["split"] ?? "?")" }
        XCTAssertEqual(policies.first, "split=0", "the attach didn't go by the remembered zoom: \(attach)")
        XCTAssertEqual(policies.last, "split=1", "the split window kept the tall size: \(attach)")
    }

    private func attachSummary(_ events: [Event]) -> [String] {
        events.filter { ["clientSize.policy", "clientSize.sent", "pane.paused", "redraw.settled"].contains($0.name) }.map {
            "\($0.name) " + $0.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        }
    }

    /// The Ink switch soak: `VOICEMUX_SOAK_SWITCHES` menu switches (16 unless set) between the two panes of a zoomed
    /// window running Claude Code, over a link 300 ms each way. Off unless `VOICEMUX_SOAK=1` reaches the test runner,
    /// as the other soaks are. Each switch prints an `INKSOAK` line: the pane's tap's time, how many screens shown unheld in
    /// the seconds sampled after it had rows narrower than the window, the first such screen's width, and the switch's hold
    /// (`redraw.settled`), for comparing a build against another. It asserts nothing. `VOICEMUX_SOAK_SAMPLE_SECONDS`
    /// (2.5) and `VOICEMUX_SOAK_REST_SECONDS` (1.5) pace it: a recording for people to watch goes faster.
    @MainActor
    func testSoakInkSwitchesOverASlowLink() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["VOICEMUX_SOAK"] == "1", "the Ink switch soak runs only with VOICEMUX_SOAK=1")
        let count = Int(env["VOICEMUX_SOAK_SWITCHES"] ?? "16") ?? 16
        let sampleSeconds = Double(env["VOICEMUX_SOAK_SAMPLE_SECONDS"] ?? "2.5") ?? 2.5
        let restSeconds = Double(env["VOICEMUX_SOAK_REST_SECONDS"] ?? "1.5") ?? 1.5
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "latency=300-300"
        launch(redraw: "ink_box=30", panes: [0, 1])
        func rowWidth(_ row: String?) -> Int { row.map { $0.trimmingCharacters(in: .whitespaces).count } ?? 0 }
        let width = rowWidth(try readRows().rows.first)
        XCTAssertGreaterThan(width, 20, "the zoomed pane didn't draw its rows")
        for index in 0..<count {
            let target = (index + 1) % 2
            let mark = try eventMark()
            // As goToPane, timed from the pane's own tap rather than the menu's.
            app.buttons["terminal.navigation"].tap()
            let window = app.buttons["terminal.navigation.window.window-0"]
            XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
            window.tap()
            let pane = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND identifier ENDSWITH '.connect'"
            )).element(boundBy: target)
            XCTAssertTrue(pane.waitForExistence(timeout: 3), "no pane \(target) in the menu")
            let tapped = Date()
            pane.tap()
            let samples = sampleScreens(for: sampleSeconds)
            let unheld = samples.filter { !$0.isHeld }.map { rowWidth($0.top) }
            let events = try readEvents(since: mark)
            let settled = events.filter { $0.name == "redraw.settled" }.map {
                "\($0["cause"] ?? "?")/\($0["ended"] ?? "?")/\($0["duration_ms"] ?? "?")/first=\($0["first_output_ms"] ?? "?")"
            }.joined(separator: ",")
            print(
                "INKSOAK i=\(index) to=\(target) tap=\(String(format: "%.3f", tapped.timeIntervalSince1970)) "
                    + "width=\(width) samples=\(samples.count) unheld=\(unheld.count) "
                    + "narrow=\(unheld.filter { $0 != width }.count) first_unheld=\(unheld.first.map(String.init) ?? "none") "
                    + "settled=[\(settled)]"
            )
            RunLoop.current.run(until: Date().addingTimeInterval(restSeconds))
        }
    }

    /// A reconnect while scrolled up, with a spinner redrawing 12 times a second: the restored place should hold
    /// with few reapplications and no visible jump.
    @MainActor
    func testBaselineReconnectWithSpinner() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "\(Self.scrolledDropAfter)"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"] = "25"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] = "1"
        launch(redraw: "spinner_fps=12", scrollback: 600)
        try scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        let before = try readRows()
        XCTAssertGreaterThan(before.rowsAboveBottom, 0, "the swipe didn't scroll the pane up: \(before)")
        let mark = try eventMark()

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        let back = Date()
        let samples = sampleScreens(for: 8)
        let after = try readRows()
        attachScreenshot("after-reconnect")
        let events = try readEvents(since: mark)
        let restored = events.last("anchor.restored")
        let released = events.last("anchor.released")
        record("ReconnectWithSpinner", ([
            ("anchor_reapplied_lines", events.count("anchor.reapplied")),
            ("anchor_reapplied_total", released?["reapplied"] ?? "none"),
            ("anchor_released_reason", released?["reason"] ?? "none"),
            ("history_rows", restored?["history_rows"] ?? "none"),
            ("anchor_found", restored?["found"] ?? "none"),
            ("top_before", before.rows.first ?? ""),
            ("top_after", after.rows.first ?? ""),
        ] as Metrics) + sampleMetrics(samples, from: back))
    }

    /// A reconnect while scrolled up, with a spinner redrawing 12 times a second, shows only the restored place.
    /// The held place used to look for its rows on every change by moving the live viewport a screen at a time,
    /// and each look reached the screen for a frame, blending with the restored place into doubled text. A frame
    /// is too short for a screenshot, so the surface's count of viewport moves is what's checked: once the last
    /// screen gives way, the rows are on screen and nothing needs moving.
    @MainActor
    func testReconnectWhileScrolledUpWithASpinnerShowsOnePosition() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "\(Self.scrolledDropAfter)"
        launch(redraw: "spinner_fps=12", scrollback: 600)
        try scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        let before = try readRows()
        XCTAssertGreaterThan(before.rowsAboveBottom, 0, "the swipe didn't scroll the pane up: \(before)")
        let mark = try eventMark()

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        let shown = try readRows()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let later = try readRows()
        attachScreenshot("after-reconnect")
        let released = try waitForEvent("anchor.released", since: mark, timeout: 10)
        let after = try readRows()
        let events = try readEvents(since: mark)
        let moves = later.offsetSets - shown.offsetSets
        record("ReconnectWithSpinnerOnePosition", ([
            ("viewport_sets_in_3s", moves),
            ("anchor_reapplied_total", released["reapplied"] ?? "none"),
            ("anchor_released_reason", released["reason"] ?? "none"),
            ("anchor_changes", released["changes"] ?? "none"),
            ("anchor_reapplied_lines", events.count("anchor.reapplied")),
            ("redraw_settled", events.count("redraw.settled")),
        ] as Metrics))
        // The same surface both times: its count only grows.
        XCTAssertGreaterThanOrEqual(moves, 0, "the pane's surface changed between the reads (\(shown), \(later))")
        XCTAssertEqual(later.maxRow, shown.maxRow, "the pane's history changed between the reads (\(shown), \(later))")
        XCTAssertLessThanOrEqual(moves, 3, "the viewport moved \(moves) times in the 3 s after the last screen went")
        // The spinner ran through the hold: it saw a dozen or more terminal changes.
        XCTAssertGreaterThanOrEqual(
            Int(released["changes"] ?? "") ?? 0, 12, "the spinner didn't change the terminal: \(released.fields)"
        )
        XCTAssertLessThanOrEqual(
            Int(released["reapplied"] ?? "") ?? .max, 3, "the held place was put back too often: \(released.fields)"
        )
        XCTAssertEqual(after.rows, before.rows, "the reconnected pane isn't at the rows it showed (\(before), \(after))")
    }

    /// A reconnect while scrolled up, with a spinner redrawing 12 times a second and the pane paused, recaptured and
    /// redrawn after it (`VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT`): the last screen stays until the restored
    /// place is settled (its rows still for the stable window, `anchor.stable`, or its hold over, `anchor.released`),
    /// so the user never sees the place being put back; after it the pane shows the rows it showed before, put back
    /// at most three times, and nothing moves the viewport while no frame covers it.
    @MainActor
    func testReconnectWhileScrolledUpDoesNotJump() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "\(Self.scrolledDropAfter)"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"] = "25"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] = "1"
        // Shows `terminal.reconnect.kept` while the last screen is kept.
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        launch(redraw: "spinner_fps=12", scrollback: 600)
        try scrollUpIntoHistory(atLeast: 1, maxSwipes: 4)
        let before = try readRows()
        XCTAssertGreaterThan(before.rowsAboveBottom, 0, "the swipe didn't scroll the pane up: \(before)")
        let mark = try eventMark()

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        let kept = element("terminal.reconnect.kept")
        XCTAssertTrue(kept.waitForExistence(timeout: 30), "no last screen was kept")
        XCTAssertTrue(kept.waitForNonExistence(timeout: 30), "the last screen was kept for good")
        let gone = try readRows()
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        let released = try waitForEvent("anchor.released", since: mark, timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let after = try readRows()
        attachScreenshot("after-reconnect")
        let events = try readEvents(since: mark)
        // `anchor.awaiting`: the last screen waits for the restored place, and goes only once it settles, after it.
        let awaiting = events.firstIndex { $0.name == "anchor.awaiting" }
        let settle = awaiting.flatMap { index in
            events[index...].first { $0.name == "anchor.stable" || $0.name == "anchor.released" }
        }
        record("ReconnectScrolledUpDoesNotJump", ([
            ("awaited", awaiting != nil),
            ("settled_by", settle?.name ?? "none"),
            ("settled_reapplied", settle?["reapplied"] ?? "none"),
            ("settled_after_ms", settle?["after_ms"] ?? "none"),
            ("anchor_reapplied_total", released["reapplied"] ?? "none"),
            ("anchor_searches", released["searches"] ?? "none"),
            ("anchor_released_reason", released["reason"] ?? "none"),
            ("anchor_changes", released["changes"] ?? "none"),
            ("anchor_reapplied_lines", events.count("anchor.reapplied")),
            ("viewport_sets_after_kept", after.offsetSets - gone.offsetSets),
            ("unheld_sets_after_kept", after.unheldOffsetSets - gone.unheldOffsetSets),
            ("top_before", before.rows.first ?? ""),
            ("top_after", after.rows.first ?? ""),
        ] as Metrics))
        XCTAssertNotNil(awaiting, "the last screen didn't wait for the restored place: \(events.map(\.name))")
        XCTAssertNotNil(settle, "the restored place never settled: \(events.map(\.name))")
        // The spinner ran through the hold: it saw a dozen or more terminal changes.
        XCTAssertGreaterThanOrEqual(
            Int(released["changes"] ?? "") ?? 0, 12, "the spinner didn't change the terminal: \(released.fields)"
        )
        XCTAssertEqual(
            after.unheldOffsetSets - gone.unheldOffsetSets, 0,
            "the viewport moved with nothing over it after the last screen went (\(gone), \(after))"
        )
        XCTAssertLessThanOrEqual(
            Int(released["reapplied"] ?? "") ?? .max, 3, "the held place was put back too often: \(released.fields)"
        )
        XCTAssertEqual(after.rows, before.rows, "the reconnected pane isn't at the rows it showed (\(before), \(after))")
    }

    /// A reprint inside one synchronized update (DEC mode 2026) 3 s long, after turning to landscape: the block
    /// or the hold should cover it.
    @MainActor
    func testBaselineSyncBlock() throws {
        launch(redraw: "reprint_on_resize,sync_block=3000", scrollback: 600)
        let mark = try eventMark()
        let shown = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = sampleScreens(for: 6)
        let events = try readEventsAfterResize(since: mark)
        XCUIDevice.shared.orientation = .portrait
        record("SyncBlock", ([("clientSize_sent", events.count("clientSize.sent"))] as Metrics)
            + settledMetrics(events) + sampleMetrics(samples, from: shown))
    }

    /// A spinner that never stops after a resize's reprint (turning to landscape): the hold can only end at its
    /// cap, and the screen it lets go to should be whole.
    @MainActor
    func testBaselineSpinnerAfterReprint() throws {
        launch(redraw: "reprint_on_resize,spinner_fps=12", scrollback: 600)
        let mark = try eventMark()
        let shown = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = sampleScreens(for: 4)
        let events = try readEventsAfterResize(since: mark)
        attachScreenshot("after-reprint")
        XCUIDevice.shared.orientation = .portrait
        record("SpinnerAfterReprint", ([("clientSize_sent", events.count("clientSize.sent"))] as Metrics)
            + settledMetrics(events) + sampleMetrics(samples, from: shown))
    }

    /// A live region taller than the screen, erased and drawn again four times a second: its rows should match
    /// tmux's after each redraw, with none doubled.
    @MainActor
    func testBaselineStraddlingLiveRegion() throws {
        launch(redraw: "straddle_live=34", scrollback: 100)
        let samples = sampleScreens(for: 4)
        let rows = try readRows()
        attachScreenshot("live-region")
        let tops = samples.compactMap(\.top)
        record("StraddlingLiveRegion", ([
            ("top_rows", rows.rows.joined(separator: " / ")),
            ("doubled_top_rows", rows.rows.count - Set(rows.rows).count),
            ("distinct_tops_sampled", Set(tops).count),
            ("samples", samples.count),
        ] as Metrics))
    }

    /// A full-screen program (vim) on the alternate screen: its last row should end above the toolbar's keys.
    @MainActor
    func testBaselineAlternateScreen() throws {
        launch(redraw: "alternate_after=12", scrollback: 100)
        let mark = try eventMark()
        let deadline = Date().addingTimeInterval(20)
        var rows = try readRows()
        while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            rows = try readRows()
        }
        XCTAssertTrue((rows.rows.first ?? "").contains("alternate"), "the pane never went to its alternate screen: \(rows)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let events = try readEvents(since: mark)
        let bottom = app.descendants(matching: .any)["terminal.surface.bottom"].firstMatch
        let key = app.buttons["terminal.toolbar-key.0"]
        attachScreenshot("alternate-screen")
        record("AlternateScreen", ([
            ("on_alternate", (rows.rows.first ?? "").contains("alternate")),
            ("top_row", rows.rows.first ?? ""),
            ("surface_bottom_y", bottom.exists ? bottom.frame.maxY : -1),
            ("toolbar_key_top_y", key.exists ? key.frame.minY : -1),
            ("clientSize_sent", events.count("clientSize.sent")),
            ("pane_resized", events.count("pane.resized")),
        ] as Metrics) + settledMetrics(events))
    }

    /// A full-screen program's entry repaint (`ESC[?1049h`, then `ESC[H ESC[2J` on its alternate screen) isn't Ink's
    /// full clear: no clear is noted, so no frame is held over it and the history isn't taken as rewritten.
    @MainActor
    func testAFullScreenProgramsEntryRepaintIsNoClear() throws {
        launch(redraw: "alternate_after=12", scrollback: 100)
        let mark = try eventMark()
        let deadline = Date().addingTimeInterval(20)
        var rows = try readRows()
        while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            rows = try readRows()
        }
        XCTAssertTrue((rows.rows.first ?? "").contains("alternate"), "the pane never went to its alternate screen: \(rows)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot("alternate-entry")
        XCTAssertNil(try readEvents(since: mark).last("pane.cleared"), "the entry repaint was taken for a full clear")
    }

    /// A second client wider than the phone holds the windows at its width: the pane should be scaled to fit,
    /// never cut at the right edge.
    @MainActor
    func testBaselineWiderSecondClient() throws {
        launch(redraw: "wide_client_after=12", scrollback: 100)
        let mark = try eventMark()
        let before = try readDocument()
        let resized = try waitForEvent("pane.resized", since: mark, timeout: 25)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = try readDocument()
        let events = try readEvents(since: mark)
        attachScreenshot("wide-client")
        record("WiderSecondClient", ([
            ("tmux_cells", resized["tmux_cells"] ?? "?"),
            ("surface_cells", resized["surface_cells"] ?? "?"),
            ("mismatch", resized["mismatch"] ?? "?"),
            ("pane_resized", events.count("pane.resized")),
            ("surface_width_before", before["surfaceWidth"] ?? 0),
            ("surface_width_after", after["surfaceWidth"] ?? 0),
            ("pane_width", after["width"] ?? 0),
            ("surface_wider_than_pane", (after["surfaceWidth"] ?? 0) > (after["width"] ?? 0) + 1),
        ] as Metrics) + settledMetrics(events))
    }

    /// A second client wider than the phone holds the window at its width: the pane is fitted to the screen's
    /// width, never cut at the right edge, and with the keyboard up its cursor's row still sits above the toolbar,
    /// the slide taken in the pane's own, unscaled rows (smoothness plan Task 5.3).
    @MainActor
    func testAWiderSecondClientsPaneIsFittedAndItsCursorStaysAboveTheKeyboard() throws {
        launch(redraw: "wide_client_after=2,reprint_on_resize", scrollback: 100)
        let scaled = try waitForEvent("pane.scaled", timeout: 25)
        XCTAssertLessThan(Double(scaled["scale"] ?? "1") ?? 1, 1, "the pane wasn't scaled: \(scaled)")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let fitted = try readDocument()
        let screenWidth = Double(app.windows.firstMatch.frame.width)
        XCTAssertLessThan(fitted["fit"] ?? 1, 1, "\(fitted)")
        XCTAssertLessThanOrEqual(
            fitted["screenWidth"] ?? .infinity, screenWidth + 1, "the pane runs past the screen's right edge: \(fitted)"
        )
        attachScreenshot("wide-client-fitted")

        showKeyboard()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let up = try readDocument()
        let toolbarKey = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(toolbarKey.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(up["cursorScreenBottom"] ?? -1, 0, "the fitted pane shows no cursor: \(up)")
        XCTAssertLessThanOrEqual(
            up["cursorScreenBottom"] ?? .infinity, Double(toolbarKey.frame.minY) + 0.5,
            "the fitted pane's cursor is under the keyboard's toolbar: \(up)"
        )
        attachScreenshot("wide-client-keyboard")
    }

    /// A large reprint after a resize, 20,000 lines (about 400 KB): the main thread's share is for Instruments;
    /// this records how long the app takes to take it all and settle. The plan's 1 MB (lines of 50 characters)
    /// ends the simulated session: its first print arrives as a single `%output` line of that size.
    @MainActor
    func testBaselineLargeReprint() throws {
        launch(redraw: "reprint_on_resize", scrollback: 20_000, settle: 12)
        // The first print of the 20,000 lines has to finish before the app answers taps quickly again: its
        // history stops growing (at the terminal's scrollback limit, short of the 20,000).
        var history = try readRows()
        let deadline = Date().addingTimeInterval(60)
        var steady = 0
        while Date() < deadline, steady < 3 {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let next = try readRows()
            steady = next.maxRow == history.maxRow ? steady + 1 : 0
            history = next
        }
        XCTAssertGreaterThanOrEqual(steady, 3, "the first print's history never stopped growing: \(history)")
        let mark = try eventMark()
        let shown = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        let samples = sampleScreens(for: 8)
        let events = try readEventsAfterResize(since: mark, timeout: 30)
        let after = try readRows()
        attachScreenshot("after-large-reprint")
        XCUIDevice.shared.orientation = .portrait
        record("LargeReprint", ([
            ("history_rows_before", history.maxRow),
            ("history_rows_after", after.maxRow),
            ("clientSize_sent", events.count("clientSize.sent")),
        ] as Metrics) + settledMetrics(events) + sampleMetrics(samples, from: shown))
    }

    // MARK: Launch

    /// A scenario's numbers, by name.
    typealias Metrics = [(String, Any)]

    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }

    /// Opens the seeded session on the simulated server with `redraw`'s modes (any list, even empty, makes the
    /// server follow the app's size), each pane printing `scrollback` lines, and waits `settle` seconds for them.
    @MainActor
    private func launch(
        redraw: String, scrollback: Int = 0, panes: [Int] = [0], zoomed: Bool = false, settle: TimeInterval = 4
    ) {
        let paneList = panes.map(String.init).joined(separator: ",")
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":["# + paneList + #"],"zoomed":"# + "\(zoomed)" + "}]"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = redraw
        if scrollback > 0 { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)" }
        launchSeededSimulatorTerminal()
        hideKeyboard()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        XCTAssertTrue(element("terminal.log.events").waitForExistence(timeout: 5), "no log events probe")
        XCTAssertTrue(element("terminal.pane.rows").exists, "no pane rows probe")
        XCTAssertTrue(element("terminal.pane.document").exists, "no pane document probe")
    }

    @MainActor
    private func showKeyboard(timeout: TimeInterval = 8) {
        guard !app.keyboards.firstMatch.exists else { return }
        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: timeout), "the keyboard didn't come up")
    }

    @MainActor
    private func hideKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.tap()
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
    }

    /// Zooms or unzooms the window's pane at `index` (in the menu's order) with the navigation menu's pane action.
    @MainActor
    private func togglePaneZoom(at index: Int) {
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let pane = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        )).element(boundBy: index)
        XCTAssertTrue(pane.waitForExistence(timeout: 3), "no pane \(index) in the menu")
        pane.tap()
        let zoom = app.buttons["terminal.navigation.pane-action.zoom"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 3), "no Zoom action for pane \(index)")
        zoom.tap()
    }

    /// The index of the window's current pane (in the menu's order), as the navigation menu marks it; the menu is
    /// closed again by going to that pane.
    @MainActor
    private func currentPaneIndex() -> Int? {
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
        let index = rows.allElementsBoundByIndex.firstIndex { $0.value as? String == "Current" }
        let connects = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND identifier ENDSWITH '.connect'"
        ))
        connects.element(boundBy: index ?? 0).tap()
        return index
    }

    /// Goes to the window's pane at `index` (in the menu's order) through the navigation menu.
    @MainActor
    private func goToPane(at index: Int, in windowName: String = "window-0") {
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.\(windowName)"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let pane = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND identifier ENDSWITH '.connect'"
        )).element(boundBy: index)
        XCTAssertTrue(pane.waitForExistence(timeout: 3), "no pane \(index) in the menu")
        pane.tap()
    }

    // MARK: Instruments

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// One line of `terminal.log.events`: its number, its event and its fields.
    struct Event {
        let number: Int
        let name: String
        let fields: [String: String]

        subscript(_ key: String) -> String? { fields[key] }
    }

    /// The log events the probe keeps, after the one numbered `since`. The probe keeps only its last 150, so a
    /// read after a mark fails when the oldest it still has came later than the one after the mark: events since
    /// the mark were dropped, and a count of them would be short.
    @MainActor
    private func readEvents(since mark: Int = 0) throws -> [Event] {
        let kept = try readKeptEvents()
        if mark > 0, let oldest = kept.first, oldest.number > mark + 1 {
            XCTFail("the log events probe dropped events after \(mark): the oldest it keeps is \(oldest.number)")
        }
        return kept.filter { $0.number > mark }
    }

    /// Every log event the probe keeps, oldest first.
    @MainActor
    private func readKeptEvents() throws -> [Event] {
        let probe = element("terminal.log.events")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no log events probe")
        let text = try XCTUnwrap(probe.value as? String, "the log events probe has no value")
        return text.split(separator: "\n").compactMap { line -> Event? in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 2, let number = Int(words[0]) else { return nil }
            var fields: [String: String] = [:]
            for word in words.dropFirst(2) {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            return Event(number: number, name: words[1], fields: fields)
        }
    }

    /// The log events after `since`, once a `pane.resized` is among them: a rotation resizes the pane later than
    /// the keyboard did.
    @MainActor
    private func readEventsAfterResize(since mark: Int, timeout: TimeInterval = 15) throws -> [Event] {
        _ = try waitForEvent("pane.resized", since: mark, timeout: timeout)
        return try readEvents(since: mark)
    }

    /// The newest log event's number, to read what comes after it.
    @MainActor
    private func eventMark() throws -> Int {
        try readKeptEvents().last?.number ?? 0
    }

    /// Waits for the first `name` event after `since` that `matches`, and returns it.
    @MainActor
    private func waitForEvent(
        _ name: String,
        since mark: Int = 0,
        where matches: (Event) -> Bool = { _ in true },
        timeout: TimeInterval
    ) throws -> Event {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let event = try readEvents(since: mark).first(where: { $0.name == name && matches($0) }) { return event }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return try XCTUnwrap(nil as Event?, "no \(name) within \(timeout) s")
    }

    /// `terminal.pane.rows`: the focused pane's scroll state, whether a frame is held over it, how many times its
    /// surface set its viewport, and its top three rows.
    struct Rows: CustomStringConvertible {
        let offset: Int
        let maxRow: Int
        let length: Int
        let isHeld: Bool
        let offsetSets: Int
        /// How many of `offsetSets` were made with no frame held over the pane.
        let unheldOffsetSets: Int
        /// How many of the viewport's rows have anything on them.
        let filledRows: Int
        let rows: [String]

        var rowsAboveBottom: Int { max(0, maxRow - offset) }
        var description: String {
            "\(offset)/\(maxRow)/\(length)\(isHeld ? " held" : "") sets=\(offsetSets) unheld=\(unheldOffsetSets) \(rows)"
        }

        /// `text` as the probe gives it; nil when it isn't the probe's form.
        init?(_ text: String) {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let head = (lines.first ?? "").split(separator: " ")
            let state = (head.first ?? "").split(separator: "/").compactMap { Int($0) }
            guard state.count == 3 else { return nil }
            offset = state[0]
            maxRow = state[1]
            length = state[2]
            isHeld = head.contains("held=1")
            offsetSets = head.first { $0.hasPrefix("sets=") }.flatMap { Int($0.dropFirst("sets=".count)) } ?? 0
            unheldOffsetSets = head.first { $0.hasPrefix("unheld=") }.flatMap { Int($0.dropFirst("unheld=".count)) } ?? 0
            filledRows = head.first { $0.hasPrefix("filled=") }.flatMap { Int($0.dropFirst("filled=".count)) } ?? 0
            rows = Array(lines.dropFirst())
        }
    }

    /// Slow swipes down the terminal, a second apart, until the pane's history is scrolled at least `rows` rows up
    /// (and `screens` times the pane's length) or `maxSwipes` are spent (the caller's assertion then fails with its own message). With the tall screen on,
    /// the first rows of an upward drag scroll the tall grid's region of the document, not the history, by design,
    /// so one swipe that used to reach the history may not; with it off, the swipes the test always made are enough.
    @MainActor
    private func scrollUpIntoHistory(atLeast rows: Int = 1, screens: Int = 0, maxSwipes: Int) throws {
        for swipe in 1...maxSwipes {
            terminal.swipeDown(velocity: .slow)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let now = try readRows()
            let want = max(rows, screens * now.length)
            let document = try readDocument()
            print("scrollUpIntoHistory: swipe \(swipe): rowsAboveBottom=\(now.rowsAboveBottom) (want \(want))"
                + " travel=\(document["travel"] ?? -1) gridRest=\(document["gridRest"] ?? -1)"
                + " offsetY=\(document["offsetY"] ?? -1) \(now)")
            if now.rowsAboveBottom >= want { return }
        }
    }

    @MainActor
    private func readRows() throws -> Rows {
        let text = try XCTUnwrap(element("terminal.pane.rows").value as? String, "the pane rows probe has no value")
        return try XCTUnwrap(Rows(text), "the pane rows probe's value: \(text)")
    }

    /// `terminal.pane.document`: the focused pane's scroll view geometry, in points.
    @MainActor
    private func readDocument() throws -> [String: Double] {
        let text = try XCTUnwrap(element("terminal.pane.document").value as? String, "no pane document value")
        var values: [String: Double] = [:]
        for pair in text.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2, let value = Double(parts[1]) { values[String(parts[0])] = value }
        }
        XCTAssertNotNil(values["contentHeight"], "the pane document probe: \(text)")
        return values
    }

    /// What the screen showed at one moment: whether a frame was held over the pane, and the pane's top row.
    struct Sample {
        let at: Date
        let isHeld: Bool
        let top: String?
        /// The viewport's rows with anything on them, of `length`.
        var filled = 0
        var length = 0
    }

    /// Reads the held frame and the top row as often as the accessibility tree allows, for `seconds`.
    @MainActor
    private func sampleScreens(for seconds: TimeInterval) -> [Sample] {
        let probe = element("terminal.pane.rows")
        let deadline = Date().addingTimeInterval(seconds)
        var samples: [Sample] = []
        while Date() < deadline {
            guard let rows = (probe.value as? String).flatMap(Rows.init) else { continue }
            samples.append(Sample(
                at: Date(), isHeld: rows.isHeld, top: rows.rows.first, filled: rows.filledRows, length: rows.length
            ))
        }
        return samples
    }

    /// From samples taken after `start`: how long a frame was seen held, and how many different top rows showed
    /// while none was, which counts the screens a redraw passed through (a sampled estimate; the terminal's rows,
    /// not its frames).
    private func sampleMetrics(_ samples: [Sample], from start: Date) -> [(String, Any)] {
        let held = samples.filter(\.isHeld)
        let heldMs = held.last.map { Int($0.at.timeIntervalSince(held.first?.at ?? $0.at) * 1000) } ?? 0
        let firstHeldMs = held.first.map { Int($0.at.timeIntervalSince(start) * 1000) } ?? -1
        let visibleTops = samples.filter { !$0.isHeld }.compactMap(\.top)
        var changes = 0
        for (previous, next) in zip(visibleTops, visibleTops.dropFirst()) where previous != next { changes += 1 }
        return [
            ("samples", samples.count),
            ("held_samples", held.count),
            ("held_seen_ms", heldMs),
            ("held_first_seen_ms", firstHeldMs),
            ("visible_top_changes", changes),
            ("visible_distinct_tops", Set(visibleTops).count),
        ]
    }

    /// The `redraw.settled` events: how many, and the last one's fields.
    private func settledMetrics(_ events: [Event]) -> [(String, Any)] {
        let settled = events.filter { $0.name == "redraw.settled" }
        guard let last = settled.last else { return [("redraw_settled", 0)] }
        return [
            ("redraw_settled", settled.count),
            ("settled_cause", last["cause"] ?? "?"),
            ("settled_ended", settled.map { $0["ended"] ?? "?" }.joined(separator: "+")),
            ("settled_duration_ms", settled.map { $0["duration_ms"] ?? "?" }.joined(separator: "+")),
            ("settled_outputs", settled.map { $0["outputs"] ?? "?" }.joined(separator: "+")),
            ("settled_first_output_ms", settled.map { $0["first_output_ms"] ?? "?" }.joined(separator: "+")),
        ]
    }

    // MARK: Recording

    /// Attaches the scenario's numbers, one `key=value` a line, and prints them on one `BASELINE` line.
    private func record(_ scenario: String, _ metrics: [(String, Any)]) {
        let pairs = metrics.map { "\($0.0)=\(String(describing: $0.1).replacingOccurrences(of: " ", with: "_"))" }
        print("BASELINE \(scenario) " + pairs.joined(separator: " "))
        let attachment = XCTAttachment(string: pairs.joined(separator: "\n"))
        attachment.name = "baseline-\(scenario)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// MARK: Targets

extension RedrawSmoothnessUITests {
    /// The keyboard, the composer and the agent's bar cover the terminal's foot rather than shrink it: none of
    /// them sends tmux a client size, so the simulated Ink never reprints and the pane's text stays as it was.
    @MainActor
    func testKeyboardAndComposerNeverResizeTmux() throws {
        // A scripted agent, so its bar can come and go: it goes while the voice screen is up.
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = "live-on-start"
        app.launchEnvironment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] = "1"
        launch(redraw: "reprint_on_resize", scrollback: 100)
        // The launch sends tmux one client size, once the screen settles, and no other; with the tall screen, the
        // attach's rows shown (the window may be split until tmux's topology says) and then the tall rows, once.
        let launched = try readEvents()
        XCTAssertEqual(launched.first?.number, 1, "the log events probe dropped the launch's first events")
        let launchSizes = launched.filter { $0.name == "clientSize.sent" }
        let policy = try XCTUnwrap(launched.last("clientSize.policy"), "no client size policy was logged")
        let shown = try XCTUnwrap(policy["visible_rows"], "the policy has no shown rows")
        let tall = try XCTUnwrap(policy["rows"], "the policy has no rows")
        XCTAssertEqual(launchSizes.map { $0["rows"] ?? "?" }, shown == tall ? [tall] : [shown, tall],
                       "the launch didn't send the rows shown and then the tall rows: \(launchSizes.map(\.fields))")
        XCTAssertEqual(Set(launchSizes.map { $0["cols"] ?? "?" }), [policy["cols"] ?? "-"],
                       "the launch's sizes aren't all the policy's columns: \(launchSizes.map(\.fields))")
        let rows = try readRows()
        func step(_ name: String, _ action: () -> Void) throws {
            let mark = try eventMark()
            action()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let events = try readEvents(since: mark)
            attachScreenshot(name)
            XCTAssertEqual(events.count("clientSize.sent"), 0, "\(name) sent tmux a client size")
            XCTAssertEqual(events.count("pane.resized"), 0, "\(name) resized the pane")
            let after = try readRows()
            XCTAssertEqual(after.rows, rows.rows, "\(name) changed the pane's text: \(after), before \(rows)")
            XCTAssertEqual(after.maxRow, rows.maxRow, "\(name) changed the pane's history: \(after), before \(rows)")
        }
        try step("keyboard_up") { showKeyboard() }
        try step("keyboard_down") { hideKeyboard() }
        let field = app.textViews["terminal.composer.field"]
        try step("composer_open") {
            let toggle = app.buttons["terminal.composer.toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
        }
        try step("composer_two_lines") {
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the composer took no keyboard")
            field.typeText("first line\nsecond line")
            XCTAssertEqual(field.value as? String, "first line\nsecond line")
        }
        try step("composer_close") {
            closeComposer()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the composer didn't close")
        }

        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5), "no agent bar")
        try step("dock_live") {
            dock.tap()
            let placeholder = element("agent.dock.placeholder")
            XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5), "the conversation didn't start in the bar")
        }
        let voice = app.otherElements["agent.voice"]
        try step("dock_hidden") {
            let orb = app.buttons["agent.dock.voice"]
            XCTAssertTrue(orb.waitForExistence(timeout: 5))
            orb.tap()
            XCTAssertTrue(voice.waitForExistence(timeout: 5), "no voice screen")
            XCTAssertTrue(dock.waitForNonExistence(timeout: 5), "the agent's bar stayed under the voice screen")
        }
        try step("dock_shown") {
            dragSheetDown(voice, toY: 0.6)
            let drawer = element("agent.drawer")
            XCTAssertTrue(drawer.waitForExistence(timeout: 4), "swiping the voice screen down showed no drawer")
            dragSheetDown(drawer, toY: 0.98)
            XCTAssertTrue(drawer.waitForNonExistence(timeout: 4), "swiping the drawer down kept it")
            XCTAssertTrue(dock.waitForExistence(timeout: 5), "the agent's bar didn't come back")
        }
    }

    /// With the pane's cursor on its last row, the keyboard comes up over it: the pane's surface slides up by whole
    /// rows, in the same frame as the screen takes the keyboard's end frame, until the cursor's row ends above the
    /// keyboard and its toolbar. The composer, a shorter cover, slides it too. Each slide goes again with its cover,
    /// and none of it sends tmux a client size or changes the pane's text. The agent's bar has its own place above
    /// the toolbar, which the terminal ends above, so at rest nothing slides and the pane's top rows are in view.
    @MainActor
    func testCursorStaysAboveTheKeyboard() throws {
        launch(redraw: "reprint_on_resize", scrollback: 100)
        let rows = try readRows()
        let resting = try readDocument()
        let cell = try XCTUnwrap(resting["cellHeight"], "the pane document probe has no row height")
        XCTAssertGreaterThan(cell, 0)
        XCTAssertGreaterThan(resting["cursorBottom"] ?? -1, 0, "the pane's frame shows no cursor: \(resting)")

        /// The cursor row's bottom on the screen: the pane's top, the surface's place in it, the row in the surface.
        func cursorBottom(_ document: [String: Double]) -> Double {
            let paneTop: Double = document["screenY"] ?? 0
            let surfaceTop: Double = (document["surfaceY"] ?? 0) - (document["offsetY"] ?? 0)
            let row: Double = document["cursorBottom"] ?? 0
            return paneTop + surfaceTop + row
        }
        let toolbarKey = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(toolbarKey.waitForExistence(timeout: 5), "no toolbar key")
        let restingSlide = resting["slide"] ?? -1
        let dock = element("agent.dock")
        /// The top of what covers the terminal: `tops`, and the agent's bar when it is there.
        func coverTop(_ tops: Double...) -> Double {
            (tops + (dock.exists ? [Double(dock.frame.minY)] : [])).min() ?? 0
        }
        XCTAssertTrue(dock.exists, "no agent bar")
        XCTAssertLessThan(
            coverTop(toolbarKey.frame.minY) - cursorBottom(resting), cell + 8,
            "the cursor isn't on the pane's last row, just above the agent's bar: \(resting)"
        )
        XCTAssertEqual(restingSlide, 0, "the pane slid with only the toolbar and the agent's bar below it: \(resting)")
        // Up by the tall grid's travel alone (0 at today's size): the rows above the grid's region are history.
        XCTAssertEqual(
            (resting["offsetY"] ?? 0) - (resting["surfaceY"] ?? 0), resting["travel"] ?? 0, accuracy: 0.5,
            "the pane's top rows are lifted out of view at rest: \(resting)"
        )
        XCTAssertLessThanOrEqual(
            cursorBottom(resting), coverTop(toolbarKey.frame.minY) + 0.5,
            "the cursor's row ends under the toolbar or the agent's bar: \(resting)"
        )

        func step(_ name: String, _ action: () -> Void) throws -> (document: [String: Double], events: [Event]) {
            let mark = try eventMark()
            action()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let events = try readEvents(since: mark)
            let document = try readDocument()
            attachScreenshot(name)
            XCTAssertEqual(events.count("clientSize.sent"), 0, "\(name) sent tmux a client size")
            XCTAssertEqual(events.count("pane.resized"), 0, "\(name) resized the pane")
            let after = try readRows()
            XCTAssertEqual(after.rows, rows.rows, "\(name) changed the pane's text: \(after), before \(rows)")
            XCTAssertEqual(after.maxRow, rows.maxRow, "\(name) changed the pane's history: \(after), before \(rows)")
            return (document, events)
        }
        /// The surface moved up by more whole rows than at rest, no more than its cover's, and the cursor's row ends
        /// above `top`. The first slide came within a frame of the cover's change.
        func assertSlid(_ name: String, _ result: (document: [String: Double], events: [Event]), above top: Double) {
            let document = result.document
            let slide = document["slide"] ?? 0
            XCTAssertGreaterThan(slide, restingSlide, "\(name): the pane didn't slide: \(document)")
            // The probe prints a tenth of a point, so a row's height is off by up to 0.05 pt in it.
            XCTAssertEqual(slide / cell, (slide / cell).rounded(), accuracy: 0.1, "\(name): not whole rows: \(document)")
            XCTAssertLessThan(slide, (document["cover"] ?? 0) + cell, "\(name): slid past the cover: \(document)")
            // The surface is up by the tall grid's travel (0 at today's size) and the slide.
            XCTAssertEqual(
                (document["offsetY"] ?? 0) - (document["surfaceY"] ?? 0) - (document["travel"] ?? 0), slide,
                accuracy: 0.5, "\(name): the surface's origin didn't move by the slide: \(document)"
            )
            XCTAssertLessThanOrEqual(
                cursorBottom(document), top + 0.5, "\(name): the cursor's row ends under the cover: \(document)"
            )
            let slid = result.events.filter { $0.name == "pane.slid" }
            XCTAssertFalse(slid.isEmpty, "\(name): no pane.slid event")
            let late = Int(slid.first?["since_cover_ms"] ?? "") ?? .max
            XCTAssertLessThanOrEqual(late, 17, "\(name): the pane slid \(late) ms after the cover changed")
        }
        func assertBack(_ name: String, _ document: [String: Double]) {
            XCTAssertEqual(document["slide"] ?? -1, restingSlide, accuracy: 0.5, "\(name): the slide stayed: \(document)")
            // Up by the tall grid's travel alone (0 at today's size).
            XCTAssertEqual(
                (document["offsetY"] ?? 0) - (document["surfaceY"] ?? 0) - (document["travel"] ?? 0), restingSlide,
                accuracy: 0.5, "\(name): the surface stayed lifted: \(document)"
            )
        }

        /// The slide moved with the keyboard, on its curve, the way `sign` says (up: +1, down: -1), rather than jumping.
        func assertMovedWithTheKeyboard(_ name: String, _ events: [Event], sign: Int) {
            guard let moved = events.last("pane.slideAnimated") else {
                return XCTFail("\(name): the slide didn't move with the keyboard: \(events.map(\.name))")
            }
            XCTAssertGreaterThan((Int(moved["distance"] ?? "") ?? 0) * sign, 0, "\(name): moved the wrong way: \(moved)")
            XCTAssertGreaterThan(Int(moved["duration_ms"] ?? "") ?? 0, 0, "\(name): \(moved)")
        }

        let keyboardUp = try step("keyboard_up") { showKeyboard() }
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists, "the keyboard went")
        assertSlid("keyboard_up", keyboardUp, above: coverTop(keyboard.frame.minY, toolbarKey.frame.minY))
        assertMovedWithTheKeyboard("keyboard_up", keyboardUp.events, sign: 1)
        let keyboardDown = try step("keyboard_down") { hideKeyboard() }
        assertBack("keyboard_down", keyboardDown.document)
        assertMovedWithTheKeyboard("keyboard_down", keyboardDown.events, sign: -1)

        let field = app.textViews["terminal.composer.field"]
        let composer = try step("composer_open") {
            let toggle = app.buttons["terminal.composer.toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
        }
        XCTAssertFalse(app.keyboards.firstMatch.exists, "the composer brought the keyboard up")
        assertSlid("composer_open", composer, above: coverTop(field.frame.minY))
        // No keyboard moved, so nothing to move with.
        XCTAssertEqual(composer.events.count("pane.slideAnimated"), 0, "the composer's slide animated with no keyboard")
        assertBack("composer_close", try step("composer_close") {
            closeComposer()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the composer didn't close")
        }.document)
    }

    /// With the composer and the keyboard up, dragging the pane all the way down its history reaches its bottom
    /// row, slid: the cursor's row ends above the composer, the ↓ button goes, and nothing drops the pane back a
    /// row when the finger lifts. The scroll view's end used to map one row short of the bottom for some history
    /// lengths, from a float's error in a row's fractional height, so the slide's lift went at the rest and the
    /// cursor fell back under the composer with the ↓ button still up.
    @MainActor
    func testDraggingToTheEndWithTheComposerUpReachesTheSlidBottom() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "0"
        launch(redraw: "reprint_on_resize", scrollback: Self.endRoundingScrollback)
        let field = app.textViews["terminal.composer.field"]
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the composer took no keyboard")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let start = try readRows()
        XCTAssertEqual(start.rowsAboveBottom, 0, "the pane didn't start at its bottom: \(start)")
        let startDocument = try readDocument()
        assertTodaysDocument(startDocument, atBottom: true, "at the start")

        /// A fling in the part of the pane above the composer, from `from` to `to` (fractions of its height), left
        /// of the middle, where the ↓ button isn't.
        func fling(from: CGFloat, to: CGFloat) {
            let a = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: from))
            let b = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: to))
            a.press(forDuration: 0.02, thenDragTo: b, withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        // Up the history, flung past the slide's room: a drag let go part way down the slid rows would leave the
        // slide that much shorter, by design, and this test is about the bottom row, not that.
        for _ in 0..<4 {
            fling(from: 0.15, to: 0.45)
            if try readRows().rowsAboveBottom >= start.length { break }
        }
        let up = try readRows()
        let upDocument = try readDocument()
        XCTAssertGreaterThan(up.rowsAboveBottom, 0, "the flings didn't scroll the pane up: \(up) \(upDocument)")
        assertTodaysDocument(upDocument, atBottom: false, "scrolled up")
        XCTAssertTrue(element("terminal.scrollToBottom").waitForExistence(timeout: 3), "no ↓ button while scrolled up")

        // Down the history to its end and past it with flings, until one moves nothing.
        var last = (try readRows().offset, try readDocument()["offsetY"] ?? 0)
        for _ in 0..<10 {
            fling(from: 0.4, to: 0.1)
            let now = (try readRows().offset, try readDocument()["offsetY"] ?? 0)
            if now.0 == last.0, abs(now.1 - last.1) < 0.5 { break }
            last = now
        }
        let samples = (0..<6).compactMap { _ -> (Rows, [String: Double])? in
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            guard let rows = try? readRows(), let document = try? readDocument() else { return nil }
            return (rows, document)
        }
        attachScreenshot("dragged_to_end")
        let (rows, document) = try XCTUnwrap(samples.last)
        record("DraggedToTheEnd", [("start", "\(start)"), ("start_document", "\(startDocument)"), ("end", "\(rows)"),
                                   ("end_document", "\(document)")])
        XCTAssertEqual(rows.offset, rows.maxRow, "the flings stopped short of the bottom row: \(rows)")
        XCTAssertFalse(element("terminal.scrollToBottom").exists, "the ↓ button stayed at the bottom: \(rows)")
        let slide = document["slide"] ?? 0
        let cell = document["cellHeight"] ?? 0
        XCTAssertGreaterThan(slide, 0, "the pane didn't slide above the composer: \(document)")
        let paneTop: Double = document["screenY"] ?? 0
        let surfaceTop: Double = (document["surfaceY"] ?? 0) - (document["offsetY"] ?? 0)
        let cursorRow: Double = document["cursorBottom"] ?? 0
        let cursorBottom = paneTop + surfaceTop + cursorRow
        XCTAssertLessThanOrEqual(
            cursorBottom + cell, field.frame.minY + 0.5,
            "the cursor's row and the one under it don't end above the composer: \(document)"
        )
        for (sampleRows, sampleDocument) in samples {
            XCTAssertEqual(sampleRows.offset, sampleRows.maxRow, "the pane dropped back off its bottom: \(sampleRows)")
            assertTodaysDocument(sampleDocument, atBottom: true, "at the end")
            let lift: Double = (sampleDocument["offsetY"] ?? 0) - (sampleDocument["surfaceY"] ?? 0)
            XCTAssertEqual(
                lift, sampleDocument["slide"] ?? -1,
                accuracy: 0.5, "the slide's lift dropped after the fling: \(sampleDocument)"
            )
        }
    }

    /// With the tall screen off (`VOICEMUX_TALL_SCREEN=0`), the pane's document is as it was before the tall grid:
    /// the scroll view's window is the whole pane, nothing travels and nothing rests in the grid's region, and at the
    /// bottom the surface sits above the offset by the slide alone.
    private func assertTodaysDocument(
        _ document: [String: Double],
        atBottom: Bool,
        _ context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(document["window"] ?? -1, document["height"] ?? -2, accuracy: 0.05,
                       "\(context): the window isn't the pane: \(document)", file: file, line: line)
        XCTAssertEqual(document["travel"] ?? -1, 0, "\(context): the surface travels: \(document)", file: file, line: line)
        XCTAssertEqual(document["gridRest"] ?? 0, -1, "\(context): a rest in the grid's region: \(document)",
                       file: file, line: line)
        guard atBottom else { return }
        let lift: Double = (document["offsetY"] ?? 0) - (document["surfaceY"] ?? 0)
        XCTAssertEqual(lift, document["slide"] ?? -1, accuracy: 0.5,
                       "\(context): the surface isn't up by the slide alone: \(document)", file: file, line: line)
    }

    /// With the keyboard up the pane slides its rows above it, and a small, slow scroll up from there into the rows
    /// the slide lifted off the pane's top stays where it is let go while a spinner redraws the cursor's row: the
    /// pane keeps that rest with the ↓ button shown, and the button, or typing, brings it back to the slid bottom.
    /// Today's size and the tall screen alike. Cut 16 put every scroll shorter than the slide (16 rows on this iPhone)
    /// back at once.
    @MainActor
    func testASmallScrollUpWithTheKeyboardUpStaysWhileASpinnerDraws() throws {
        for tall in ["1", "0"] {
            if app.state != .notRunning { app.terminate() }
            app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = tall
            launch(redraw: "spinner_fps=12", scrollback: 100)
            showKeyboard()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            let slid = try readDocument()
            let cell = slid["cellHeight"] ?? 0
            let slidBottom = slid["offsetY"] ?? -1
            XCTAssertGreaterThan(slid["slide"] ?? 0, 3 * cell, "tall=\(tall): the pane didn't slide above the keyboard: \(slid)")
            XCTAssertFalse(element("terminal.scrollToBottom").exists, "tall=\(tall): a ↓ button at the slid bottom")

            // Slowly, held at the end so nothing flings: the finger moves the rows down `rows` rows, less the pan's
            // start.
            for rows in [2.0, 3.0] {
                let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.15))
                start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: CGFloat(rows * cell))),
                            withVelocity: .slow, thenHoldForDuration: 0.4)
                let name = "tall=\(tall) \(Int(rows)) rows"
                let rested = try readDocument()
                let offsetY = rested["offsetY"] ?? -1
                XCTAssertLessThan(offsetY, slidBottom - cell / 2, "\(name): the scroll went back to the slid bottom: \(rested)")
                XCTAssertEqual((slidBottom - offsetY) / cell, ((slidBottom - offsetY) / cell).rounded(), accuracy: 0.05,
                               "\(name): not a whole row up from the slid bottom: \(rested)")
                XCTAssertEqual(rested["slideRest"] ?? -1, slidBottom - offsetY, accuracy: 0.5,
                               "\(name): the pane didn't keep the rest in the slide: \(rested)")
                XCTAssertTrue(element("terminal.scrollToBottom").waitForExistence(timeout: 2), "\(name): no ↓ button")
                // The spinner redraws the cursor's row about 24 times meanwhile.
                RunLoop.current.run(until: Date().addingTimeInterval(2))
                let held = try readDocument()
                attachScreenshot("rested_\(tall)_\(Int(rows))")
                XCTAssertEqual(held["offsetY"] ?? -1, offsetY, accuracy: 0.5, "\(name): output moved the rest: \(held)")
                XCTAssertEqual(held["slideRest"] ?? -1, rested["slideRest"] ?? -2, accuracy: 0.5, "\(name): \(held)")

                // Back with the ↓ button after the first scroll, by typing after the second.
                let how = rows == 2 ? "↓" : "typing"
                if rows == 2 { element("terminal.scrollToBottom").tap() } else { app.typeText("x") }
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let back = try readDocument()
                XCTAssertEqual(back["offsetY"] ?? -1, slidBottom, accuracy: 0.5, "\(name): \(how) didn't go back: \(back)")
                XCTAssertEqual(back["slideRest"] ?? 0, -1, "\(name): \(how) left the rest in the slide: \(back)")
                XCTAssertFalse(element("terminal.scrollToBottom").exists, "\(name): the ↓ button stayed after \(how)")
            }
        }
    }

    /// How many lines the pane prints before `testDraggingToTheEndWithTheComposerUpReachesTheSlidBottom`: on this
    /// simulator's iPhone (53 px rows at 3x in an 883.3 pt pane of 33 rows), a history whose scroll view end
    /// mapped a row short of the bottom before the fix (about one length in six does).
    private static let endRoundingScrollback = 143

    /// After the ↓ button, with a spinner drawing and a full clear and reprint (Claude Code's) coming, the pane
    /// stays at its bottom and no place is put back: the button leaves the pane no kept place. It used to keep
    /// the place it scrolled away from, which a later clear would put back.
    @MainActor
    func testTheScrollToBottomButtonLeavesNoPlaceForAClearToPutBack() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "0"
        launch(
            redraw: "clear_3j_after=\(Self.scrolledClearAfter),spinner_fps=12", scrollback: 600, settle: 0
        )
        terminal.swipeDown(velocity: .slow)
        terminal.swipeDown(velocity: .slow)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let before = try readRows()
        XCTAssertGreaterThan(before.rowsAboveBottom, 0, "the swipes didn't scroll the pane up: \(before)")
        assertTodaysDocument(try readDocument(), atBottom: false, "scrolled up")
        let mark = try eventMark()
        let button = element("terminal.scrollToBottom")
        XCTAssertTrue(button.waitForExistence(timeout: 3), "no ↓ button while scrolled up")
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 3), "the ↓ button stayed after its tap")
        let tapped = Date()
        assertTodaysDocument(try readDocument(), atBottom: true, "after the ↓ button")

        // Until 5 s past the clear, or 5 s after the tap if the clear came before it: the pane stays at its bottom.
        var clearedAt: Date?
        var samples: [Rows] = []
        let deadline = Date().addingTimeInterval(Double(Self.scrolledClearAfter) + 20)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            samples.append(try readRows())
            if clearedAt == nil, try readEvents(since: mark).last("pane.cleared") != nil { clearedAt = Date() }
            if let clearedAt, Date().timeIntervalSince(clearedAt) >= 5, Date().timeIntervalSince(tapped) >= 5 { break }
        }
        attachScreenshot("after-clear")
        let events = try readEvents(since: mark)
        XCTAssertNotNil(clearedAt, "the pane never cleared: \(events.map { "\($0.name) \($0.fields)" })")
        XCTAssertNil(events.last("redraw.place"), "a clear put a place back after the ↓ button: \(events.last("redraw.place")?.fields ?? [:])")
        for sample in samples {
            XCTAssertEqual(sample.rowsAboveBottom, 0, "the pane left its bottom after the ↓ button: \(sample)")
        }
    }

    /// The tall screen (on unless `VOICEMUX_TALL_SCREEN=0`): tmux is sent 2.5 times the rows
    /// the screen shows, rounded up, and once the server's `%layout-change` gives the pane those rows, its surface
    /// is that tall (plus the overscan rows), with no mismatch.
    @MainActor
    func testTheTallScreenSendsTmuxTwoAndAHalfTimesTheShownRows() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "")
        let launched = try readEvents()
        XCTAssertEqual(launched.first?.number, 1, "the log events probe dropped the launch's first events")
        let policy = try XCTUnwrap(launched.last("clientSize.policy"), "no client size policy was logged")
        let shown = try XCTUnwrap(policy["visible_rows"].flatMap(Int.init), "the policy has no shown rows")
        let columns = try XCTUnwrap(policy["cols"].flatMap(Int.init), "the policy has no columns")
        let tall = Int((2.5 * Double(shown)).rounded(.up))
        XCTAssertGreaterThan(shown, 0)
        XCTAssertEqual(policy["factor"], "2.5")
        XCTAssertEqual(policy["tall"], "true")
        XCTAssertEqual(policy["rows"], "\(tall)")

        let sent = try XCTUnwrap(launched.last("clientSize.sent"), "no client size was sent")
        XCTAssertEqual(sent["rows"], "\(tall)", "refresh-client -C didn't ask for 2.5 x \(shown) rows")
        XCTAssertEqual(sent["cols"], "\(columns)")

        let deadline = Date().addingTimeInterval(15)
        var resized = launched.filter { $0.name == "pane.resized" }.last
        while Date() < deadline, resized?["tmux_cells"] != "\(columns)x\(tall)" {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            resized = try readEvents().last("pane.resized")
        }
        attachScreenshot("tall-screen")
        let pane = try XCTUnwrap(resized, "the pane was never resized")
        XCTAssertEqual(pane["tmux_cells"], "\(columns)x\(tall)", "the layout change didn't give the pane the tall rows")
        XCTAssertEqual(pane["mismatch"], "false", "the surface isn't tmux's size: \(pane.fields)")
        XCTAssertEqual(pane["tall"], "true")
        XCTAssertEqual(pane["factor"], "2.5")
        let overscan = try XCTUnwrap(pane["overscan_rows"].flatMap(Int.init))
        XCTAssertEqual(pane["surface_cells"], "\(columns)x\(tall + overscan)")
    }

    // MARK: The tall screen's document

    /// Panel C: the tall screen with nothing printed. The pane's first row sits at its top, under the breadcrumbs,
    /// as at today's size, the scroll view's window is the part of the tall pane above the screen's bottom edge, and
    /// the document is that window, so swipes don't scroll it.
    @MainActor
    func testEmptyPaneIsTopAligned() throws {
        try launchTall(scrollback: 0)
        let document = try readDocument()
        let rows = try readRows()
        attachScreenshot("empty")
        let window = try XCTUnwrap(document["window"], "the pane document probe has no window: \(document)")
        XCTAssertLessThan(window + 1, document["height"] ?? 0, "the tall pane's window is the whole pane: \(document)")
        XCTAssertEqual(rows.maxRow, 0, "the empty pane has history: \(rows)")
        XCTAssertEqual(document["travel"] ?? -1, 0, "the empty pane travels: \(document)")
        XCTAssertEqual(document["contentHeight"] ?? 0, window, accuracy: 0.5, "the document isn't the window: \(document)")
        XCTAssertEqual(document["offsetY"] ?? -1, 0, accuracy: 0.5, "the empty pane is scrolled: \(document)")
        XCTAssertEqual(document["surfaceY"] ?? -1, 0, accuracy: 0.5, "the surface's first row isn't at the top: \(document)")

        terminal.swipeUp(velocity: .slow)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        terminal.swipeDown(velocity: .slow)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = try readDocument()
        XCTAssertEqual(after["offsetY"] ?? -1, 0, accuracy: 0.5, "a swipe scrolled the empty pane: \(after)")
        XCTAssertEqual(after["surfaceY"] ?? -1, 0, accuracy: 0.5, "a swipe moved the empty pane's surface: \(after)")
        XCTAssertEqual(after["contentHeight"] ?? 0, window, accuracy: 0.5, "a swipe grew the document: \(after)")
    }

    /// Panel D: 60 lines on a 33-row screen with an 83-row grid. The surface travels up so the last line's row, and
    /// the cursor's under it, end just above the toolbar (or the agent's bar), with no history; swiping down then
    /// brings back the lines above the phone's top a row at a time, moving the surface while Ghostty's viewport stays
    /// at its bottom, until the first line is at the top again.
    @MainActor
    func testOutputFollowsTheCursor() throws {
        try launchTall(scrollback: 60)
        let document = try waitForStillDocument()
        let rows = try readRows()
        attachScreenshot("followed")
        let cell = try XCTUnwrap(document["cellHeight"], "the pane document probe has no row height")
        XCTAssertGreaterThan(cell, 0)
        XCTAssertEqual(rows.maxRow, 0, "60 lines on an 83-row grid made history: \(rows)")
        let travel = document["travel"] ?? 0
        XCTAssertGreaterThan(travel, 0, "the surface didn't travel: \(document)")
        XCTAssertEqual(travel / cell, (travel / cell).rounded(), accuracy: 0.1, "not whole rows: \(document)")
        let maxOffset = (document["contentHeight"] ?? 0) - (document["window"] ?? 0)
        XCTAssertEqual(document["offsetY"] ?? -1, maxOffset + (document["slide"] ?? 0), accuracy: 0.5,
                       "the pane isn't at its followed bottom: \(document)")
        XCTAssertEqual((document["offsetY"] ?? 0) - (document["surfaceY"] ?? 0), travel + (document["slide"] ?? 0),
                       accuracy: 0.5, "the surface didn't move up by its travel: \(document)")

        let top = coverTop()
        let lastLine = onScreen(document, "contentBottom")
        let cursor = onScreen(document, "cursorBottom")
        XCTAssertLessThanOrEqual(lastLine, top + 0.5, "the last line's row ends under the toolbar: \(document)")
        XCTAssertLessThanOrEqual(cursor, top + 0.5, "the cursor's row ends under the toolbar: \(document)")
        XCTAssertLessThan(top - cursor, cell + 8, "the cursor isn't on the last row above the toolbar: \(document)")

        // Down the grid's rows. With no history Ghostty's viewport has nowhere to go (its rows probe can't tell), so
        // what is checked is the document: the surface stays at the grid's top row (0) while the window comes down
        // it, each drag at least a row and to a whole row, the travel stays, and the rest the pane keeps is where the
        // window is.
        var previous = document
        for _ in 0..<12 {
            dragRows(from: 0.3, to: 0.55)
            let now = try readDocument()
            let offsetY = now["offsetY"] ?? 0
            XCTAssertEqual(now["surfaceY"] ?? -1, 0, accuracy: 0.5, "the surface left the grid's top row: \(now)")
            XCTAssertEqual(now["travel"] ?? -1, travel, accuracy: 0.5, "the travel changed in the grid's rows: \(now)")
            XCTAssertEqual(offsetY / cell, (offsetY / cell).rounded(), accuracy: 0.1, "a rest between rows: \(now)")
            XCTAssertLessThan(offsetY, (previous["offsetY"] ?? 0) - cell / 2, "a swipe down didn't scroll up a row: \(now)")
            XCTAssertEqual(now["gridRest"] ?? -1, offsetY - (now["surfaceY"] ?? 0), accuracy: 0.5,
                           "the kept rest isn't the window's place: \(now)")
            previous = now
            if offsetY < 0.5 { break }
        }
        attachScreenshot("top")
        XCTAssertEqual(previous["offsetY"] ?? -1, 0, accuracy: 0.5, "the swipes didn't reach the first line: \(previous)")
        XCTAssertEqual(previous["surfaceY"] ?? -1, 0, accuracy: 0.5, "the first row isn't at the top: \(previous)")
        XCTAssertEqual(previous["gridRest"] ?? -1, 0, accuracy: 0.5, "the top isn't kept as the grid's top row: \(previous)")
    }

    /// Panel B: 200 lines fill the 83-row grid and push the rest into the history. Swiping down from the followed
    /// bottom goes up the grid's rows and on into the history past the grid's top row: the line at the window's top
    /// moves exactly as many lines as the scroll moved rows, so none is shown twice or skipped at the seam.
    @MainActor
    func testFullGridPushesHistory() throws {
        try launchTall(scrollback: 200)
        let document = try waitForStillDocument()
        let start = try readRows()
        attachScreenshot("full")
        let cell = try XCTUnwrap(document["cellHeight"], "the pane document probe has no row height")
        XCTAssertGreaterThan(start.maxRow, 0, "200 lines made no history: \(start)")
        XCTAssertGreaterThan(document["travel"] ?? 0, 0, "the full grid didn't travel: \(document)")
        XCTAssertEqual(start.offset, start.maxRow, "the pane didn't start at its bottom: \(start)")

        /// The number of the line at the window's top: Ghostty's viewport's top line and the rows the surface moved
        /// up past it in the grid region; nil when none of the viewport's top rows is a line.
        func topLine(_ rows: Rows, _ document: [String: Double]) -> Int? {
            guard let (index, line) = rows.rows.enumerated().lazy.compactMap({ index, row in
                Self.lineNumber(row).map { (index, $0) }
            }).first else { return nil }
            let offsetY: Double = document["offsetY"] ?? 0
            let surfaceY: Double = document["surfaceY"] ?? 0
            let moved = ((offsetY - surfaceY) / cell).rounded()
            return line - index + Int(moved)
        }

        var samples: [(rows: Rows, document: [String: Double], line: Int?)] = [(start, document, topLine(start, document))]
        for _ in 0..<16 {
            dragRows(from: 0.3, to: 0.5)
            let rows = try readRows()
            let now = try readDocument()
            samples.append((rows, now, topLine(rows, now)))
            if rows.offset + 10 < rows.maxRow { break }
        }
        attachScreenshot("history")
        record("FullGridPushesHistory", samples.map { ("\($0.rows)", "\($0.document) line=\($0.line ?? -1)") })
        let last = try XCTUnwrap(samples.last)
        XCTAssertLessThan(last.rows.offset, last.rows.maxRow, "the swipes never reached the history: \(last.rows)")
        let gridRests = samples.filter { sample in
            let moved: Double = (sample.document["offsetY"] ?? 0) - (sample.document["surfaceY"] ?? 0)
            return sample.rows.offset == sample.rows.maxRow && sample.document["gridRest"] ?? -1 >= 0 && moved > 0.5
        }
        XCTAssertFalse(gridRests.isEmpty, "no rest in the grid's rows above the followed bottom")
        // Between two rests in the grid region Ghostty's viewport doesn't move, so its top line stays and `topLine`
        // changes only by the rows the surface moved: there this check comes down to the surface staying at the grid's
        // top row while the offset moves, close to a tautology. The steps that carry the weight cross the grid's top
        // row or move in the history, where Ghostty's viewport, not the offset, says which line is on top.
        for (before, after) in zip(samples, samples.dropFirst()) {
            guard let from = before.line, let to = after.line else { continue }
            let afterY: Double = after.document["offsetY"] ?? 0
            let beforeY: Double = before.document["offsetY"] ?? 0
            let scrolled = ((afterY - beforeY) / cell).rounded()
            XCTAssertEqual(to - from, Int(scrolled),
                           "the top line moved \(to - from) lines for \(Int(scrolled)) rows: \(before.rows) \(before.document) -> \(after.rows) \(after.document)")
        }
        XCTAssertGreaterThan(samples.compactMap(\.line).count, samples.count / 2, "too few top lines read: \(samples.map(\.rows))")
    }

    /// Panel E: a full-screen program (vim) on the tall screen. Two seconds in, the pane goes to its alternate
    /// screen: tmux is sent the rows above the toolbar once, and the program's last row ends above the toolbar's
    /// keys. When it leaves (`ESC[?1049l`), tmux is sent the tall rows again, once.
    @MainActor
    func testVimGetsTheVisibleRows() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "alternate_after=2,alternate_exit_after=30")
        let launched = try readEvents()
        XCTAssertEqual(launched.first?.number, 1, "the log events probe dropped the launch's first events")

        // In: the policy takes the alternate screen, and its rows go to tmux once.
        let entered = try waitForEvent("clientSize.policy", where: { $0["alt"] == "1" }, timeout: 15)
        // The tall size the screen settled on before it.
        let tall = try XCTUnwrap(
            readEvents().last { $0.name == "clientSize.policy" && $0.number < entered.number && $0["tall"] == "true" },
            "no tall size policy was logged before the alternate screen"
        )
        let tallRows = try XCTUnwrap(tall["rows"].flatMap(Int.init))
        let altRows = try XCTUnwrap(entered["alt_rows"].flatMap(Int.init), "the policy has no alternate rows")
        let shown = try XCTUnwrap(entered["visible_rows"].flatMap(Int.init))
        XCTAssertEqual(entered["rows"], "\(altRows)", "the alternate screen's policy isn't its rows: \(entered.fields)")
        XCTAssertGreaterThan(altRows, 0)
        XCTAssertLessThanOrEqual(altRows, shown)
        XCTAssertLessThan(altRows, tallRows)
        let resized = try waitForEvent(
            "pane.resized", since: entered.number, where: { $0["tmux_cells"]?.hasSuffix("x\(altRows)") == true },
            timeout: 10
        )
        XCTAssertEqual(resized["mismatch"], "false", "the surface isn't tmux's size: \(resized.fields)")
        var rows = try readRows()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            rows = try readRows()
        }
        XCTAssertTrue((rows.rows.first ?? "").contains("alternate row 1"), "the pane isn't on its alternate screen: \(rows)")
        let document = try waitForStillDocument()
        attachScreenshot("vim")
        let cell = try XCTUnwrap(document["cellHeight"], "the pane document probe has no row height")
        let key = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(key.waitForExistence(timeout: 5), "no toolbar key")
        let lastRow = onScreen(document, "contentBottom")
        XCTAssertLessThanOrEqual(lastRow, Double(key.frame.minY) + 0.5,
                                 "the program's last row ends under the toolbar's keys: \(document)")
        XCTAssertLessThan(coverTop() - lastRow, cell + 8, "a row more would fit above the toolbar: \(document)")

        // Out: the policy leaves the alternate screen, and the tall rows go to tmux once.
        let left = try waitForEvent("clientSize.policy", since: entered.number, where: { $0["alt"] == "0" }, timeout: 40)
        XCTAssertEqual(left["rows"], "\(tallRows)", "leaving didn't go back to the tall rows: \(left.fields)")
        _ = try waitForEvent("pane.resized", since: left.number, where: { $0["tall"] == "true" }, timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot("left")
        let sent = try readEvents(since: entered.number).filter { $0.name == "clientSize.sent" }
        let sentIn = sent.filter { $0.number < left.number }
        let sentOut = sent.filter { $0.number > left.number }
        XCTAssertEqual(sentIn.map { $0["rows"] ?? "?" }, ["\(altRows)"], "not one size with the alternate rows: \(sentIn.map(\.fields))")
        XCTAssertEqual(sentOut.map { $0["rows"] ?? "?" }, ["\(tallRows)"], "not one size back to the tall rows: \(sentOut.map(\.fields))")
    }

    /// The split-pane guard: a window showing two panes side by side gets the rows the screen shows from the attach
    /// on, never a tall size; zooming on a pane sends the tall rows once, and unzooming the rows shown once again.
    @MainActor
    func testASplitWindowGetsTheShownRows() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "", panes: [0, 1])
        let launched = try readEvents()
        XCTAssertEqual(launched.first?.number, 1, "the log events probe dropped the launch's first events")
        let policy = try XCTUnwrap(launched.last("clientSize.policy"), "no client size policy was logged")
        XCTAssertEqual(policy["split"], "1", "the split window's policy isn't split: \(policy.fields)")
        let shown = try XCTUnwrap(policy["visible_rows"].flatMap(Int.init), "the policy has no shown rows")
        let tall = Int((2.5 * Double(shown)).rounded(.up))
        XCTAssertEqual(policy["rows"], "\(shown)", "the split window isn't sent the rows shown: \(policy.fields)")
        // The window is split from the start: no size was ever tall, the attach's first of all.
        let policies = launched.filter { $0.name == "clientSize.policy" }
        XCTAssertEqual(policies.first?["split"], "1", "the first size was worked out as no split: \(policies.map(\.fields))")
        XCTAssertEqual(policies.compactMap { $0["tall"] }, Array(repeating: "false", count: policies.count),
                       "a tall size was worked out for the split window: \(policies.map(\.fields))")
        let sent = launched.filter { $0.name == "clientSize.sent" }
        XCTAssertFalse(sent.contains { $0["rows"] != "\(shown)" }, "a size other than the rows shown went: \(sent.map(\.fields))")
        let resized = launched.filter { $0.name == "pane.resized" }
        XCTAssertFalse(resized.contains { $0["tall"] == "true" }, "a pane was resized tall: \(resized.map(\.fields))")

        /// Toggles the zoom on the first pane: the policy takes `split`, and `rows` go to tmux once.
        func toggleZoom(split: String, rows: Int, _ name: String) throws {
            let mark = try eventMark()
            togglePaneZoom(at: 0)
            let changed = try waitForEvent("clientSize.policy", since: mark, where: { $0["split"] == split }, timeout: 10)
            XCTAssertEqual(changed["rows"], "\(rows)", "\(name): \(changed.fields)")
            _ = try waitForEvent("clientSize.sent", since: changed.number, timeout: 10)
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            attachScreenshot(name)
            let sent = try readEvents(since: mark).filter { $0.name == "clientSize.sent" }
            XCTAssertEqual(sent.map { $0["rows"] ?? "?" }, ["\(rows)"], "\(name): not one size: \(sent.map(\.fields))")
        }
        try toggleZoom(split: "0", rows: tall, "zoomed")
        try toggleZoom(split: "1", rows: shown, "unzoomed")
    }




    /// A full-screen program leaves its alternate screen with the tall screen on: the resize back to the tall rows
    /// (a held redraw) brings the shell's screen back, and the pane follows its bottom again, the travel the shell's
    /// frame asks for taken at the hold's end though the shell then draws nothing more. Keyboard down and up. It used
    /// to keep no travel, so the window showed the tall grid's top rows with the prompt and cursor below it.
    @MainActor
    func testLeavingTheAlternateScreenFollowsTheBottomAgain() throws {
        for keyboard in [false, true] {
            if app.state != .notRunning { app.terminate() }
            app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
            launch(redraw: "alternate_after=20,alternate_exit_after=28", scrollback: 200)
            if keyboard { showKeyboard() }
            let name = keyboard ? "keyboard up" : "keyboard down"
            _ = try waitForEvent("pane.resized", where: { $0["tall"] == "true" }, timeout: 15)
            let before = try waitForStillDocument()
            let rowsBefore = try readRows()
            let travel = try XCTUnwrap(before["travel"], "\(name): no travel in \(before)")
            XCTAssertGreaterThan(travel, 0, "\(name): the shell's screen didn't travel: \(before)")
            let entered = try waitForEvent("clientSize.policy", where: { $0["alt"] == "1" }, timeout: 20)
            let left = try waitForEvent("clientSize.policy", since: entered.number, where: { $0["alt"] == "0" }, timeout: 20)
            _ = try waitForEvent("pane.resized", since: left.number, where: { $0["tall"] == "true" }, timeout: 10)
            // The hold over the resize ends, and the shell draws nothing after it.
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            let after = try waitForStillDocument()
            let rowsAfter = try readRows()
            attachScreenshot("left_\(keyboard ? "up" : "down")")
            XCTAssertEqual(rowsAfter.rows.first, rowsBefore.rows.first, "\(name): not the shell's screen: \(rowsAfter)")
            XCTAssertEqual(rowsAfter.offset, rowsAfter.maxRow, "\(name): Ghostty's viewport left its bottom: \(rowsAfter)")
            XCTAssertEqual(after["travel"] ?? -1, travel, accuracy: 0.5, "\(name): the travel wasn't taken again: \(after)")
            let maxOffset = (after["contentHeight"] ?? 0) - (after["window"] ?? 0)
            XCTAssertEqual(after["offsetY"] ?? -1, maxOffset + (after["slide"] ?? 0), accuracy: 0.5,
                           "\(name): the pane isn't at its followed bottom: \(after)")
            let cursor = onScreen(after, "cursorBottom")
            XCTAssertLessThanOrEqual(cursor, coverTop() + 0.5, "\(name): the cursor's row is under the cover: \(after)")
            XCTAssertGreaterThan(cursor, Double(after["screenY"] ?? 0), "\(name): the cursor is above the pane: \(after)")
        }
    }

    /// A full-screen program leaves its alternate screen with the keyboard up and the tall screen on: the resize back
    /// to the tall rows holds the shell's frame where it was shown until the hold ends, and then the slide and the
    /// travel move together. The slide used to follow the frames under the held picture, with no travel yet: their
    /// cursor sat deep in the tall grid, so the held picture rose about 15 rows and the tall grid's top rows (old
    /// history) showed under it for the whole hold (cut 17's htop video, any program).
    @MainActor
    func testLeavingTheAlternateScreenHoldsTheShellsFrameWhereItWasShown() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "alternate_after=20,alternate_exit_after=28", scrollback: 200)
        showKeyboard()
        _ = try waitForEvent("pane.resized", where: { $0["tall"] == "true" }, timeout: 15)
        let entered = try waitForEvent("clientSize.policy", where: { $0["alt"] == "1" }, timeout: 20)
        let left = try waitForEvent("clientSize.policy", since: entered.number, where: { $0["alt"] == "0" }, timeout: 20)
        let sent = try waitForEvent("clientSize.sent", since: left.number, timeout: 10)
        let settled = try waitForEvent("redraw.settled", since: sent.number, where: { $0["cause"] == "resize" },
                                       timeout: 10)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let after = try waitForStillDocument()
        // The hold's end slides, in the step that takes the travel: from a cursor in the window. Under the hold a
        // slide took the cursor of a tall grid yet to travel, far below the window.
        let window = try XCTUnwrap(after["window"], "no window in \(after)")
        let held = try readEvents(since: sent.number).filter { $0.number < settled.number }
        let slid = held.filter { $0.name == "pane.slid" }
        let offTheWindow = slid.filter { Double($0["cursor_bottom"] ?? "") ?? 0 > window + 0.5 }
        XCTAssertTrue(offTheWindow.isEmpty,
                      "the held frame slid for a cursor below the \(window) pt window: \(offTheWindow.map(\.fields)) "
                          + "(\(held.map(\.name)))")
        attachScreenshot("left_held")
        let cursor = onScreen(after, "cursorBottom")
        XCTAssertLessThanOrEqual(cursor, coverTop() + 0.5, "the cursor's row is under the cover after the hold: \(after)")
        XCTAssertGreaterThan(cursor, Double(after["screenY"] ?? 0), "the cursor is above the pane after the hold: \(after)")
    }

    /// Full-screen programs start over a slow link with the tall screen on: the shell's frame keeps its travel until the
    /// program's first frame is on screen. Ghostty's route says alternate screen a frame before the renderer draws it,
    /// and dropping the travel then showed the tall grid's top rows for a frame or two (htop's entry). The scroll probe
    /// watches every frame (`GhosttyScrollFrameOracle`'s `altEntry`), as the scroll soak's #4 does, at rest.
    @MainActor
    func testAFullScreenProgramsEntryKeepsTheShellsFrameInPlaceUntilItsFirstFrame() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "seed=4,latency=50-400,coalesce=0.3,stall=0.03:1000-2000"
        launch(redraw: "alt=repaint,alt_fps=1,alt_toggle=6", scrollback: 600)
        let entered = try waitForEvent("clientSize.policy", where: { $0["alt"] == "1" }, timeout: 30)
        // Three more entries, each a toggle's 12 s apart.
        _ = try waitForEvent("clientSize.policy", since: entered.number, where: { $0["alt"] == "0" }, timeout: 30)
        RunLoop.current.run(until: Date().addingTimeInterval(36))
        attachScreenshot("entries")
        let oracle = app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch
        XCTAssertTrue(oracle.waitForExistence(timeout: 5), "no scroll oracle probe")
        let report = (oracle.value as? String) ?? ""
        let summary = report.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertTrue(summary.contains(" altEntry="), "the oracle's report couldn't be read: \(summary)")
        XCTAssertTrue(summary.contains(" altEntry=0 "), "the shell's frame moved before the program's first frame:\n\(report)")
    }

    /// The user rests a little way up the tall grid while the link stalls, and the stalled output then arrives in one
    /// burst of more rows than the rest is below the grid's top. A rest made with no output coming wasn't pinned, and a
    /// pin from main after the burst came a frame late: the frame drawn at Ghostty's bottom no longer had the place's
    /// rows, and the window showed the grid's top, 50 to 65 rows too new, for a frame. A pin going back to the bottom
    /// as the burst came lost the place the same way, to the bottom. Ghostty now stops its viewport at the place's row
    /// under its lock (the follow limit), so the burst's first frame is drawn there. The scroll probe watches every
    /// frame (`GhosttyScrollFrameOracle`) through four rests, each met by bursts that way: no flicker,
    /// bounce, jump or move in the history at rest. The place going into the history is no move (`jumpUp` from a line
    /// to the same line), and `dragJitter` under the finger is scroll's known race (`ScrollSoakUITests.knownRace`).
    @MainActor
    func testARestInTheGridKeepsItsPlaceThroughTheBurstAfterAStall() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        // Every send stalls 2.5 s and the ones after it ride with it: the output comes in bursts of about 150 rows,
        // more than any rest is below the grid's top, and every rest is made in a stall.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "seed=7,coalesce=1,stall=1:2500-2500"
        launch(redraw: "appends=60", scrollback: 600)
        let oracle = element("terminal.scroll.oracle")
        XCTAssertTrue(oracle.waitForExistence(timeout: 5), "no scroll oracle probe")
        func drag(_ from: Double, _ to: Double, velocity: XCUIGestureVelocity) {
            let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: from))
            let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: to))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.15)
        }
        for _ in 0..<4 {
            // Back to the bottom, then a short drag up: the scroll rests a few rows into the grid.
            drag(0.7, 0.2, velocity: .fast)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            drag(0.3, 0.35, velocity: .slow)
            // Bursts past the rest, and the pin's return once one is over.
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        attachScreenshot("rested")
        let report = (oracle.value as? String) ?? ""
        let attachment = XCTAttachment(string: report)
        attachment.name = "oracle"
        attachment.lifetime = .keepAlways
        add(attachment)
        let summary = report.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertTrue(summary.contains(" failures="), "the oracle's report couldn't be read: \(summary)")
        let moves = report.split(separator: "\n").filter { line in
            guard line.hasPrefix("! "),
                  !["dragJitter", "settle", "gridDrift"].contains(where: { line.hasPrefix("! \($0) ") })
            else { return false }
            guard line.hasPrefix("! jumpUp ") else { return true }
            // "from bottom line 1090 to line 1090": the place went into the history where it was.
            let lines = line.components(separatedBy: " line ").dropFirst().map { $0.prefix { $0.isNumber } }
            return Set(lines).count != 1
        }
        XCTAssertTrue(moves.isEmpty, "the picture moved under a rest in the grid:\n" + moves.joined(separator: "\n")
            + "\n\n\(report)")
    }

    /// With the keyboard up, a full-screen program on its alternate screen is shown from its top: no slide and no tall
    /// grid travel lift its first rows behind the top bars (cut 17's video, any such program). It gets the rows above
    /// the keyboard's toolbar, the tall screen on or off: the one time the keyboard resizes tmux. With the tall screen
    /// off the user reads the history when it starts, and gets that place back when it ends; with it on, at the bottom,
    /// the bottom (`testLeavingTheAlternateScreenFollowsTheBottomAgain`).
    @MainActor
    func testAFullScreenProgramFitsAboveTheKeyboardTheOneTimeTheKeyboardResizesTmux() throws {
        for tall in ["1", "0"] {
            if app.state != .notRunning { app.terminate() }
            app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = tall
            launch(redraw: "alternate_after=20,alternate_exit_after=30", scrollback: 200)
            showKeyboard()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            var placeBefore: String?
            if tall == "0" {
                // Up into the history before the program starts, past the slide's rows (a place of their own).
                try scrollUpIntoHistory(atLeast: 3, maxSwipes: 6)
                let rows = try readRows()
                XCTAssertLessThan(rows.offset, rows.maxRow, "tall=\(tall): the drag didn't reach the history: \(rows)")
                placeBefore = rows.rows.first
            }
            var rows = try readRows()
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                rows = try readRows()
            }
            XCTAssertTrue((rows.rows.first ?? "").contains("alternate row 1"), "tall=\(tall): no full-screen program: \(rows)")
            // The rows above the keyboard go to tmux, and the program draws them all again.
            let fitted = try waitForEvent("clientSize.policy", where: { $0["alt"] == "1" && $0["keyboard"] == "1" },
                                          timeout: 10)
            let altRows = try XCTUnwrap(fitted["rows"])
            _ = try waitForEvent("pane.resized", since: fitted.number,
                                 where: { $0["tmux_cells"]?.hasSuffix("x\(altRows)") == true }, timeout: 10)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let shown = try waitForStillDocument()
            attachScreenshot("alternate_\(tall)")
            XCTAssertEqual(shown["slide"] ?? -1, 0, accuracy: 0.5, "tall=\(tall): the program slid: \(shown)")
            XCTAssertEqual(shown["travel"] ?? -1, 0, accuracy: 0.5, "tall=\(tall): the program traveled: \(shown)")
            XCTAssertEqual((shown["offsetY"] ?? -1) - (shown["surfaceY"] ?? 0), 0, accuracy: 0.5,
                           "tall=\(tall): the program's first row isn't at the pane's top: \(shown)")
            let cell = shown["cellHeight"] ?? 0
            let lastRow = onScreen(shown, "contentBottom")
            XCTAssertLessThanOrEqual(lastRow, coverTop() + 0.5,
                                     "tall=\(tall): the program's last row is under the keyboard's toolbar: \(shown)")
            XCTAssertLessThan(coverTop() - lastRow, cell + 8, "tall=\(tall): a row more would fit above it: \(shown)")

            if let placeBefore {
                // The program ends: back to the history place the user left.
                while Date() < deadline.addingTimeInterval(15), (rows.rows.first ?? "").contains("alternate") {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                    rows = try readRows()
                }
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
                rows = try readRows()
                XCTAssertEqual(rows.rows.first, placeBefore, "tall=\(tall): not back at the history place: \(rows)")
                XCTAssertLessThan(rows.offset, rows.maxRow, "tall=\(tall): dropped to the bottom: \(rows)")
            }
        }
    }

    /// Launches with the tall screen on the simulated server that follows the client's size, `scrollback` lines in
    /// the pane, and waits for tmux's tall rows to reach the pane.
    @MainActor
    private func launchTall(scrollback: Int) throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        launch(redraw: "", scrollback: scrollback)
        let deadline = Date().addingTimeInterval(15)
        var resized = try readEvents().last("pane.resized")
        while Date() < deadline, resized?["tall"] != "true" {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            resized = try readEvents().last("pane.resized")
        }
        XCTAssertEqual(resized?["tall"], "true", "the pane never took the tall rows")
        XCTAssertEqual(resized?["mismatch"], "false", "the surface isn't tmux's size: \(resized?.fields ?? [:])")
    }

    /// The pane's document once two reads half a second apart agree.
    @MainActor
    private func waitForStillDocument(timeout: TimeInterval = 10) throws -> [String: Double] {
        let deadline = Date().addingTimeInterval(timeout)
        var last = try readDocument()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            let now = try readDocument()
            if now == last { return now }
            last = now
        }
        return last
    }

    /// Output that arrives while a finger holds the pane at its bottom waits below the finger (the user's choice): on
    /// the short screen with the keyboard up, the finger in the slide's room, the line under the finger stays, and
    /// after the finger lifts the view stays there, with the scroll to bottom button counting the lines that came.
    @MainActor
    func testOutputDuringADragAtTheBottomWaitsBelowTheFinger() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "0"
        try assertOutputDuringADragWaitsBelowTheFinger(keyboard: true)
    }

    /// The same in the tall grid, the keyboard down.
    @MainActor
    func testOutputDuringADragInTheTallGridWaitsBelowTheFinger() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        try assertOutputDuringADragWaitsBelowTheFinger(keyboard: false)
    }

    /// Scrolled up while lines come, the scroll to bottom button is the arrow alone: it says no count, on screen or to
    /// VoiceOver. The count of lines that came (not how far up the view is) goes on for tests. Tapping the button goes
    /// to the bottom, and the count goes; a toolbar key, as typing does, goes there too.
    @MainActor
    func testTheScrollToBottomButtonShowsNoCountOfTheNewLines() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "0"
        app.launchEnvironment["VOICEMUX_UI_TEST_NEW_ROWS"] = "1"
        launch(redraw: "appends=8", scrollback: 400)
        try scrollUpIntoHistory(atLeast: 40, maxSwipes: 5)
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitForExistence(timeout: 3), "scrolling up didn't show the button")
        let first = newLines()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let second = newLines()
        attachScreenshot("scrolled up")
        // About 16 lines in 2 s; the rows above the bottom are 40 or more.
        XCTAssertGreaterThanOrEqual(second - first, 8, "the count didn't follow the output: \(first) then \(second)")
        XCTAssertLessThan(second - first, 30, "the count isn't the lines that came: \(first) then \(second)")
        XCTAssertEqual(button.label, "Scroll to bottom", "the button says more than the arrow does")
        let value = (button.value as? String) ?? ""
        XCTAssertEqual(value, "", "the button carries a value: \(value)")
        let counts = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] ' new'"))
        let shown = counts.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(shown, [], "a count of new lines is on screen")

        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 3), "the button didn't take the pane to the bottom")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertEqual(try readRows().rowsAboveBottom, 0, "the pane didn't follow the output at its bottom")

        try scrollUpIntoHistory(atLeast: 40, maxSwipes: 5)
        XCTAssertTrue(button.waitForExistence(timeout: 3), "scrolling up again didn't show the button")
        let again = newLines()
        XCTAssertLessThan(again, second, "the count didn't start again from the bottom: \(again)")
        app.buttons["terminal.toolbar-key.0"].tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 3), "a toolbar key didn't take the pane to the bottom")
    }

    /// The new lines below the scrolled-up pane, from the hidden test element (`terminal.scroll.newRows`, with
    /// VOICEMUX_UI_TEST_NEW_ROWS).
    @MainActor
    private func newLines() -> Int {
        let element = app.descendants(matching: .any)["terminal.scroll.newRows"].firstMatch
        return (element.value as? String).flatMap { Int($0) } ?? 0
    }

    /// The number of the line at the window's top: Ghostty's viewport's top line and the rows the surface is moved up
    /// past the window's top (the tall grid's travel or the slide's lift); nil when no top row is a line.
    private func windowTopLine(_ rows: Rows, _ document: [String: Double], cell: Double) -> Int? {
        guard let (index, line) = rows.rows.enumerated().lazy.compactMap({ index, row in
            Self.lineNumber(row).map { (index, $0) }
        }).first else { return nil }
        let offsetY: Double = document["offsetY"] ?? 0
        let surfaceY: Double = document["surfaceY"] ?? 0
        return line - index + Int(((offsetY - surfaceY) / cell).rounded())
    }

    /// The window's top line once it has held for three reads 0.3 s apart, within 6 s; nil if it never did.
    @MainActor
    private func restingTopLine(cell: Double) throws -> Int? {
        let deadline = Date().addingTimeInterval(6)
        var last: Int?
        var same = 0
        while Date() < deadline {
            let line = windowTopLine(try readRows(), try readDocument(), cell: cell)
            same = line != nil && line == last ? same + 1 : 0
            if same >= 2 { return line }
            last = line
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return nil
    }

    /// A finger takes the pane at its bottom, three rows down (past the scroll's slop and the bottom's half row), and
    /// holds it there for 3 s while 8 lines a second come.
    @MainActor
    private func assertOutputDuringADragWaitsBelowTheFinger(keyboard: Bool) throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_NEW_ROWS"] = "1"
        launch(redraw: "appends=8", scrollback: 400)
        if keyboard { showKeyboard() }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let cell = try XCTUnwrap(try readDocument()["cellHeight"], "no row height")
        let start = try readRows()
        XCTAssertEqual(start.rowsAboveBottom, 0, "the pane didn't start at its bottom: \(start)")
        let before = try XCTUnwrap(windowTopLine(start, try readDocument(), cell: cell), "no line on top: \(start)")
        let frame = terminal.frame
        let from = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.3)
        try TouchPath.play([TouchPath.Touch(start: from, segments: [
            .move(to: CGPoint(x: from.x, y: from.y + 3 * CGFloat(cell)), over: 0.3),
            .hold(3),
        ])])
        let rows = try readRows()
        let document = try readDocument()
        let after = try XCTUnwrap(windowTopLine(rows, document, cell: cell), "no line on top: \(rows)")
        attachScreenshot("lifted")
        // Held, the top line is up to three rows above the one before, give or take the lines that came before the
        // finger did; followed, it is about 24 lines below it.
        XCTAssertLessThanOrEqual(after - before, 6,
                                 "the output moved the lines under the finger: line \(before) to \(after) \(rows) \(document)")
        XCTAssertGreaterThanOrEqual(after - before, -6, "the drag went further than three rows: \(before) to \(after)")
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitForExistence(timeout: 2), "the view left off the bottom has no button")

        // Lifted, the view stays where the finger left it while more lines come. The synthesized hold sends no event
        // while the finger rests, so the lift can carry the move's velocity on as a deceleration: the scroll's, not
        // the output's, so the place is read once it rests.
        let rested = try XCTUnwrap(try restingTopLine(cell: cell), "the view never came to rest")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let laterRows = try readRows()
        let laterDocument = try readDocument()
        let later = windowTopLine(laterRows, laterDocument, cell: cell)
        XCTAssertEqual(later, rested, "the output moved the view after the finger lifted: \(rows) \(document) then "
                       + "\(laterRows) \(laterDocument)")
        XCTAssertGreaterThanOrEqual(newLines(), 20, "the lines that came below aren't counted")
    }

    /// tmux holds the window at its own size (83x44 on the simulated server) and takes the client's tall size late,
    /// after the pane has drawn, as a phone saw a layout change 3.4 s after the size it sent. The pane goes on drawing
    /// its text, before the late size and after it (it went blank for good).
    @MainActor
    func testAWindowTakingTheClientsSizeLateStaysDrawn() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE"] = "8"
        launch(redraw: "", scrollback: 40, settle: 3)
        try assertPaneDrawn("before the late size")
        RunLoop.current.run(until: Date().addingTimeInterval(7))
        try assertPaneDrawn("after the late size")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        try assertPaneDrawn("3 s after the late size")
    }

    /// The same with only the rows held: the width follows the client at once, the height (44 rows for the client's
    /// 83) late. The pane draws its text throughout (it was blank from the start).
    @MainActor
    func testAWindowHoldingOnlyItsRowsStaysDrawn() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE"] = "8"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY"] = "1"
        launch(redraw: "", scrollback: 40, settle: 3)
        try assertPaneDrawn("while the rows are held")
        RunLoop.current.run(until: Date().addingTimeInterval(7))
        try assertPaneDrawn("after the late rows")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        try assertPaneDrawn("3 s after the late rows")
    }

    /// The pane shows text: bright pixels, the theme's ink, make up more than 0.5% of its text area (left of the middle
    /// and between its top chrome and its toolbar), as a screenshot shows it. A blank pane has none.
    @MainActor
    private func assertPaneDrawn(_ when: String) throws {
        let shot = terminal.screenshot()
        let shown = XCTAttachment(screenshot: shot)
        shown.name = when
        shown.lifetime = .keepAlways
        add(shown)
        let ink = try XCTUnwrap(Self.inkFraction(shot.image), "no pixels in the screenshot")
        let rows = try readRows()
        let document = try readDocument()
        XCTAssertGreaterThan(ink, 0.005, "\(when): the pane drew nothing (ink \(ink)); its rows: \(rows) \(document)")
    }

    /// The share of bright pixels (any channel over 120 of 255) in `image`'s text area: its left 60%, from 15% to 55%
    /// of its height.
    static func inkFraction(_ image: UIImage) -> Double? {
        guard let cg = image.cgImage else { return nil }
        let width = cg.width, height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var bright = 0, total = 0
        for y in Int(Double(height) * 0.15)..<Int(Double(height) * 0.55) {
            for x in 0..<Int(Double(width) * 0.6) {
                let offset = (y * width + x) * 4
                total += 1
                if max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > 120 { bright += 1 }
            }
        }
        return total > 0 ? Double(bright) / Double(total) : nil
    }

    /// A slow drag down the terminal, left of the middle, held before the finger lifts so it doesn't coast.
    @MainActor
    private func dragRows(from: CGFloat, to: CGFloat) {
        let a = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: from))
        let b = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: to))
        a.press(forDuration: 0.1, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    /// Where `key` (a row's bottom in the surface) is on the screen: the pane's top, the surface's place in it.
    private func onScreen(_ document: [String: Double], _ key: String) -> Double {
        let paneTop: Double = document["screenY"] ?? 0
        let surfaceTop: Double = (document["surfaceY"] ?? 0) - (document["offsetY"] ?? 0)
        let row: Double = document[key] ?? 0
        return paneTop + surfaceTop + row
    }

    /// The top of what covers the terminal's foot with nothing up: the toolbar's keys, and the agent's bar.
    @MainActor
    private func coverTop() -> Double {
        let key = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(key.waitForExistence(timeout: 5), "no toolbar key")
        let dock = element("agent.dock")
        return ([Double(key.frame.minY)] + (dock.exists ? [Double(dock.frame.minY)] : [])).min() ?? 0
    }

    /// Drags `sheet` by its top edge down to `y`, a fraction of the screen's height.
    @MainActor
    private func dragSheetDown(_ sheet: XCUIElement, toY y: CGFloat) {
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 6))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)))
    }
}

private extension Array where Element == RedrawSmoothnessUITests.Event {
    func count(_ name: String) -> Int { filter { $0.name == name }.count }
    func last(_ name: String) -> Element? { last { $0.name == name } }
}
