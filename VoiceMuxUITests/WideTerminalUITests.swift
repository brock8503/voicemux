import XCTest

/// The terminal width setting over 100%: tmux is sent the wider columns and the window is laid out at its full
/// width, wider than the screen, for the user to pan.
///
/// The instruments are DEBUG probes on the terminal: `terminal.pan` (the pan's offset and how far it can go, in
/// whole points, "<offset>/<maxOffset>") and `terminal.log.events` (the client size events, numbered).
final class WideTerminalUITests: VoiceMuxUITestCase {
    /// At 200% tmux gets twice the screen's columns and the window runs a screen's width past it, shown from its
    /// left edge.
    @MainActor
    func testAtTwiceTheWidthTheWindowIsWiderThanTheScreen() throws {
        launch(widthPercent: 200)
        let policy = try waitForEvent("clientSize.policy") { $0["width_percent"] == "200" }
        let columns = try XCTUnwrap(policy["cols"].flatMap(Int.init), "the policy has no columns")
        XCTAssertGreaterThan(columns, 0)
        let sent = try waitForEvent("clientSize.sent") { $0["cols"] == "\(2 * columns)" }
        XCTAssertEqual(sent["cols"], "\(2 * columns)", "refresh-client -C didn't ask for twice the screen's columns")

        let screenWidth = app.windows.firstMatch.frame.width
        let pan = try waitForPan { $0.maxOffset >= 0.9 * screenWidth }
        attachScreenshot("twice-the-width")
        XCTAssertEqual(pan.offset, 0, "the wide window isn't shown from its left edge: \(pan)")
        XCTAssertGreaterThanOrEqual(
            pan.maxOffset, 0.9 * screenWidth, "the window doesn't run a screen's width past the screen: \(pan)"
        )
    }

    /// At 100% the window fits the screen as today: tmux gets the screen's columns and there is nothing to pan.
    @MainActor
    func testAtTheScreensWidthNothingPans() throws {
        launch(widthPercent: 100)
        let policy = try waitForEvent("clientSize.policy") { $0["width_percent"] == "100" }
        let columns = try XCTUnwrap(policy["cols"].flatMap(Int.init), "the policy has no columns")
        let sent = try waitForEvent("clientSize.sent")
        XCTAssertEqual(sent["cols"], "\(columns)", "tmux wasn't sent the screen's columns")

        let pan = try readPan()
        attachScreenshot("the-screens-width")
        XCTAssertEqual(pan.offset, 0, "the window panned at 100%: \(pan)")
        XCTAssertEqual(pan.maxOffset, 0, "the window can pan at 100%: \(pan)")
    }

    /// Over 100% a sideways drag pans the wide window and stays on it, though there is another window to go to.
    @MainActor
    func testOverTheScreensWidthASidewaysDragPansAndKeepsTheWindow() throws {
        launch(widthPercent: 150, windows: 2)
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)
        _ = try waitForPan { $0.maxOffset > 0 }

        terminal.swipeLeft(velocity: .slow)
        let pan = try waitForPan { $0.offset > 0 }
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        attachScreenshot("sideways-drag-over-the-width")
        XCTAssertGreaterThan(pan.offset, 0, "the sideways drag didn't pan: \(pan)")
        XCTAssertTrue(title.label.hasSuffix("window-0"), "the sideways drag switched windows: \(title.label)")
    }

    /// At 100% the same drag switches to the next window, as before the setting.
    @MainActor
    func testAtTheScreensWidthASidewaysDragStillSwitchesWindows() throws {
        launch(widthPercent: 100, windows: 2)
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)

        terminal.swipeLeft(velocity: .slow)
        let moved = NSPredicate { _, _ in title.label.hasSuffix("window-1") }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 10)
        attachScreenshot("sideways-drag-at-the-width")
        XCTAssertEqual(result, .completed, "the sideways drag didn't switch windows: \(title.label)")
        let pan = try readPan()
        XCTAssertEqual(pan.offset, 0, "the window panned at 100%: \(pan)")
    }

    /// A drag that starts down the history and drifts sideways scrolls the history and doesn't pan.
    @MainActor
    func testADiagonalDragInTheHistoryDoesNotPan() throws {
        launch(widthPercent: 200, scrollback: 300)
        _ = try waitForPan { $0.maxOffset > 0 }
        let before = try scrollIntoHistory()

        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: -20, dy: 200)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let after = try readScrollPosition()
        let pan = try readPan()
        attachScreenshot("diagonal-drag-in-the-history")
        XCTAssertNotEqual(after, before, "the mostly vertical drag didn't scroll the history")
        XCTAssertEqual(pan.offset, 0, "the mostly vertical drag panned: \(pan)")
    }

    /// A drag that starts sideways and drifts down pans and leaves the history where it was.
    @MainActor
    func testASidewaysDragDoesNotScrollTheHistory() throws {
        launch(widthPercent: 200, scrollback: 300)
        _ = try waitForPan { $0.maxOffset > 0 }
        let before = try scrollIntoHistory()

        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: -200, dy: 20)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        let pan = try waitForPan { $0.offset > 0 }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        let after = try readScrollPosition()
        attachScreenshot("sideways-drag-in-the-history")
        XCTAssertGreaterThan(pan.offset, 0, "the mostly sideways drag didn't pan: \(pan)")
        XCTAssertEqual(after, before, "the mostly sideways drag scrolled the history")
    }

    // MARK: Launch

    /// Opens the seeded session on the simulated server, which follows the app's size, at the terminal width
    /// `widthPercent`: `windows` one-pane windows ("window-0" on, then "window-1"), each with `scrollback` lines
    /// that run past the widest screen.
    @MainActor
    private func launch(widthPercent: Int, windows: Int = 1, scrollback: Int = 40) {
        let windowList = (0..<windows).map { #"{"id":\#($0),"index":\#($0),"name":"window-\#($0)","panes":[\#($0)]}"# }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = "[\(windowList.joined(separator: ","))]"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"] = "400"
        app.launchEnvironment["VOICEMUX_UI_TEST_TERMINAL_WIDTH"] = "\(widthPercent)"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_POSITION"] = "1"
        launchSeededSimulatorTerminal()
        if app.keyboards.firstMatch.exists {
            app.buttons["terminal.keyboard"].tap()
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        }
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(element("terminal.log.events").waitForExistence(timeout: 5), "no log events probe")
    }

    // MARK: Instruments

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }

    /// `terminal.scroll.position`: where the pane is scrolled, "<rows above the bottom>/<rows>|<top row>".
    @MainActor
    private func readScrollPosition() throws -> String {
        let probe = element("terminal.scroll.position")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no scroll position probe")
        return try XCTUnwrap(probe.value as? String, "the scroll position probe has no value")
    }

    /// Drags the pane down slowly until it shows its history (rows above the bottom over 0), at most five times,
    /// and returns the position once it rests.
    @MainActor
    private func scrollIntoHistory() throws -> String {
        var position = ""
        for _ in 0..<5 {
            let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            start.press(
                forDuration: 0.05,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: 250)),
                withVelocity: .slow,
                thenHoldForDuration: 0.3
            )
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            position = try readScrollPosition()
            if (position.split(separator: "/").first.flatMap { Int($0) } ?? 0) > 0 { break }
        }
        XCTAssertGreaterThan(
            position.split(separator: "/").first.flatMap { Int($0) } ?? 0, 0, "the drags didn't reach the history: \(position)"
        )
        return position
    }

    /// `terminal.pan`: the pan's offset and how far it can go.
    struct Pan: CustomStringConvertible {
        let offset: CGFloat
        let maxOffset: CGFloat

        var description: String { "\(Int(offset))/\(Int(maxOffset))" }

        /// `text` as the probe gives it; nil when it isn't the probe's form.
        init?(_ text: String) {
            let parts = text.split(separator: "/").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            offset = CGFloat(parts[0])
            maxOffset = CGFloat(parts[1])
        }
    }

    @MainActor
    private func readPan() throws -> Pan {
        let probe = element("terminal.pan")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no pan probe")
        let text = try XCTUnwrap(probe.value as? String, "the pan probe has no value")
        return try XCTUnwrap(Pan(text), "the pan probe's value isn't <offset>/<maxOffset>: \(text)")
    }

    /// Reads the pan until `matches` holds, or returns the last read once `timeout` passes (the caller's
    /// assertions then fail with their own messages).
    @MainActor
    private func waitForPan(timeout: TimeInterval = 15, where matches: (Pan) -> Bool) throws -> Pan {
        let deadline = Date().addingTimeInterval(timeout)
        var pan = try readPan()
        while !matches(pan), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            pan = try readPan()
        }
        return pan
    }

    /// One line of `terminal.log.events`: its event and its fields.
    struct Event {
        let name: String
        let fields: [String: String]

        subscript(_ key: String) -> String? { fields[key] }
    }

    @MainActor
    private func readEvents() throws -> [Event] {
        let probe = element("terminal.log.events")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no log events probe")
        let text = try XCTUnwrap(probe.value as? String, "the log events probe has no value")
        return text.split(separator: "\n").compactMap { line -> Event? in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 2, Int(words[0]) != nil else { return nil }
            var fields: [String: String] = [:]
            for word in words.dropFirst(2) {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            return Event(name: words[1], fields: fields)
        }
    }

    /// Waits for the latest `name` event that `matches`, and returns it.
    @MainActor
    private func waitForEvent(
        _ name: String, timeout: TimeInterval = 15, where matches: (Event) -> Bool = { _ in true }
    ) throws -> Event {
        let deadline = Date().addingTimeInterval(timeout)
        var events = try readEvents()
        while Date() < deadline {
            if let event = events.last(where: { $0.name == name && matches($0) }) { return event }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            events = try readEvents()
        }
        return try XCTUnwrap(
            events.last { $0.name == name && matches($0) },
            "no matching \(name) within \(timeout) s; events: \(events.map { "\($0.name) \($0.fields)" })"
        )
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
