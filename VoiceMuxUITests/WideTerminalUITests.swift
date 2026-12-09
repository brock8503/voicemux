import XCTest

/// The terminal width setting over 100%: tmux is sent the wider columns and the window is laid out at its full
/// width, wider than the screen, for the user to pan.
///
/// The instruments are DEBUG probes on the terminal: `terminal.pan` (the pan's offset and how far it can go, in
/// whole points, "<offset>/<maxOffset>"), `terminal.pane.document` (its `cursorX`, the cursor's left edge on the
/// screen) and `terminal.log.events` (the client size events, numbered).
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
        XCTAssertFalse(element("terminal.pan.indicator").exists, "the position bar showed at 100%")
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

    // MARK: Pinch to resize text

    /// Each size a pinch passes draws as it is reached, held halfway, before the lift sends tmux its one new size:
    /// each pane's surface draws its cells at that size (Ghostty's own cell height grows step by step) and keeps
    /// tmux's columns, rather than a larger frame filled with more cells of the old size. The text takes half the
    /// pinch's scale, so a spread to twice the distance makes it half again as large.
    @MainActor
    func testEachSizeAPinchReachesDrawsBeforeItsLift() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_PINCH_RESIZES_TEXT"] = "1"
        launch(widthPercent: 100, windows: 2, splitsTheFirstWindow: true)
        let start = try settledCellHeight()
        let mark = try lastEventNumber()
        try pinch(by: 2, holdingHalfway: 1)
        let larger = try settledCellHeight()
        attachScreenshot("pinched-out")

        let events = try readEvents().filter { $0.number > mark }
        XCTAssertEqual(events.filter { $0.name == "clientSize.sent" }.count, 1, "a pinch should send tmux one size")
        let lift = try XCTUnwrap(events.firstIndex { $0.name == "clientSize.sent" }, "the pinch sent tmux no size")
        let resizes = events[..<lift].filter { $0.name == "pane.resized" }
        // The height in pixels of the cells each surface draws, from its own size: its pixels over its rows.
        func drawnCellHeight(_ event: Event) -> Int? {
            guard let px = event["surface_px"]?.split(separator: "x").last.flatMap({ Int($0) }),
                  let rows = event["surface_cells"]?.split(separator: "x").last.flatMap({ Int($0) }), rows > 0
            else { return nil }
            return Int((Double(px) / Double(rows)).rounded())
        }
        let heightsPerPane = Dictionary(grouping: resizes) { $0["pane"] ?? "" }
            .mapValues { $0.compactMap(drawnCellHeight) }
        let mostSteps = heightsPerPane.values.max { Set($0).count < Set($1).count } ?? []
        XCTAssertGreaterThanOrEqual(
            Set(mostSteps).count, 3,
            "the panes didn't draw their cells at the sizes the pinch passed before its lift: \(heightsPerPane)"
        )
        XCTAssertEqual(mostSteps, mostSteps.sorted(), "a pinch out drew a step's cells smaller: \(mostSteps)")
        let mismatched = resizes.filter { event in
            let surface = event["surface_cells"]?.split(separator: "x").first
            let tmux = event["tmux_cells"]?.split(separator: "x").first
            return surface != tmux
        }
        XCTAssertTrue(
            mismatched.isEmpty,
            "a step drew more or fewer columns than tmux's, at the old font: \(mismatched.map(\.fields))"
        )
        // Twice the spread takes the text half again larger (half the pinch's scale), not twice as large.
        XCTAssertEqual(larger / start, 1.5, accuracy: 0.15, "cell height \(start) became \(larger)")
    }

    /// "Pinch to resize text" is off until the user turns it on. On, a pinch on a split window resizes the terminal's
    /// text, up for a pinch out and down for a pinch in, and never zooms a pane: the pane stays half the screen.
    /// tmux gets one new size for each pinch, at its end. Settings' Font size and the app's own text (Settings'
    /// Font size row) stay as they were.
    @MainActor
    func testAPinchResizesOnlyTheTerminalsTextOnceTurnedOn() throws {
        launch(widthPercent: 100, windows: 2, splitsTheFirstWindow: true)
        openSettingsFromTerminal()
        let toggle = pinchResizesTextSwitch()
        XCTAssertEqual(toggle.value as? String, "0", "Pinch to resize text is on before the user turns it on")
        let fontSize = element("settings.font-size")
        XCTAssertTrue(revealInSettings(fontSize), "no Font size in Settings")
        let fontSizeBefore = "\(fontSize.label) \(String(describing: fontSize.value))"
        let fontSizeRowHeight = fontSize.frame.height
        XCTAssertTrue(revealInSettings(toggle))
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "1", "Pinch to resize text didn't turn on")
        closeSettings()

        let start = try settledCellHeight()
        let paneWidth = try readDocument("width")
        XCTAssertLessThan(paneWidth, screenWidth * 0.75, "the split window starts zoomed: \(paneWidth)")
        var mark = try lastEventNumber()
        try pinch(by: 2)
        let larger = try settledCellHeight()
        attachScreenshot("pinched-out")
        XCTAssertGreaterThan(larger, start, "a pinch out didn't make the text larger")
        XCTAssertEqual(try eventCount("clientSize.sent", after: mark), 1, "a pinch should send tmux one new size")
        XCTAssertLessThan(try readDocument("width"), screenWidth * 0.75, "the pinch zoomed the pane")

        mark = try lastEventNumber()
        try pinch(by: 0.5)
        let smaller = try settledCellHeight()
        attachScreenshot("pinched-in")
        XCTAssertLessThan(smaller, larger, "a pinch in didn't make the text smaller")
        XCTAssertEqual(try eventCount("clientSize.sent", after: mark), 1, "a pinch should send tmux one new size")
        XCTAssertLessThan(try readDocument("width"), screenWidth * 0.75, "the pinch zoomed the pane")

        openSettingsFromTerminal()
        XCTAssertTrue(revealInSettings(fontSize), "no Font size in Settings")
        XCTAssertEqual(
            "\(fontSize.label) \(String(describing: fontSize.value))", fontSizeBefore,
            "the pinch changed Settings' Font size"
        )
        XCTAssertEqual(fontSize.frame.height, fontSizeRowHeight, accuracy: 0.5, "the pinch changed the app's text")
        XCTAssertEqual(pinchResizesTextSwitch().value as? String, "1")
    }

    /// With "Pinch to resize text" off, as it starts, a pinch out on a split window zooms its pane, as before.
    @MainActor
    func testWithThePinchToResizeTextOffAPinchStillZoomsThePane() throws {
        launch(widthPercent: 100, windows: 2, splitsTheFirstWindow: true)
        let start = try settledCellHeight()
        let split = try readDocument("width")
        XCTAssertLessThan(split, screenWidth * 0.75, "the split window starts zoomed: \(split)")
        try pinch(by: 2)
        let deadline = Date().addingTimeInterval(10)
        while try readDocument("width") < screenWidth * 0.75, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        attachScreenshot("pinched-out-to-zoom")
        XCTAssertGreaterThan(try readDocument("width"), screenWidth * 0.75, "the pinch didn't zoom the pane")
        XCTAssertEqual(try settledCellHeight(), start, "the pinch changed the text's size")
    }

    /// At 150% a pinch to resize text changes the text and leaves the pan where the user left it.
    @MainActor
    func testAPinchToResizeTextOverTheScreensWidthDoesNotPan() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_PINCH_RESIZES_TEXT"] = "1"
        launch(widthPercent: 150)
        _ = try waitForPan { $0.maxOffset > 0 }
        // A short drag, held still before it lifts so it doesn't glide: the pan rests part way, where a new width
        // after the pinch can't move it by clamping it.
        let frame = terminal.frame
        let from = CGPoint(x: frame.midX + 40, y: frame.midY)
        try TouchPath.play(from: from, [.move(to: CGPoint(x: from.x - 80, y: from.y), over: 0.8), .hold(0.4)])
        let panned = try waitForRestingPan()
        XCTAssertGreaterThan(panned.offset, 20, "the drag didn't pan: \(panned)")
        XCTAssertLessThan(panned.offset, panned.maxOffset - 40, "the drag panned to the edge: \(panned)")
        let start = try settledCellHeight()

        try pinch(by: 1.6)
        let larger = try settledCellHeight()
        let after = try waitForRestingPan()
        attachScreenshot("text-pinched-over-the-width")
        XCTAssertGreaterThan(larger, start, "the pinch didn't make the text larger")
        XCTAssertEqual(after.offset, panned.offset, accuracy: 1, "the pinch panned: \(panned) then \(after)")
    }

    /// Settings wins: changing Font size there gives the terminal Settings' size again, and so does turning
    /// "Pinch to resize text" off.
    @MainActor
    func testSettingsFontSizeOrTurningThePinchOffClearsThePinchedSize() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_PINCH_RESIZES_TEXT"] = "1"
        launch(widthPercent: 100)
        let start = try settledCellHeight()
        try pinch(by: 2)
        XCTAssertGreaterThan(try settledCellHeight(), start, "the pinch didn't make the text larger")

        // "Use default size" off sets Font size to 10, the default size's own.
        openSettingsFromTerminal()
        let useDefault = app.switches["settings.use-default-font"]
        XCTAssertTrue(revealInSettings(useDefault), "no Use default size")
        XCTAssertEqual(useDefault.value as? String, "1")
        useDefault.switches.firstMatch.tap()
        closeSettings()
        XCTAssertEqual(try settledCellHeight(), start, accuracy: 0.5, "Font size in Settings didn't win over the pinch")

        try pinch(by: 2)
        XCTAssertGreaterThan(try settledCellHeight(), start, "the second pinch didn't make the text larger")
        openSettingsFromTerminal()
        let toggle = pinchResizesTextSwitch()
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        closeSettings()
        XCTAssertEqual(try settledCellHeight(), start, accuracy: 0.5, "turning the pinch off kept its size")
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

    /// Over 100% a diagonal drag moves the terminal both ways at once, as a map pans: it pans the window sideways
    /// and scrolls the pane's history, and never switches windows though there is another to go to.
    @MainActor
    func testADiagonalDragPansAndScrollsTheHistoryTogether() throws {
        launch(widthPercent: 150, windows: 2, scrollback: 300)
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        _ = try waitForPan { $0.maxOffset > 0 }
        let before = try scrollIntoHistory()

        let frame = terminal.frame
        let from = CGPoint(x: frame.minX + frame.width * 0.7, y: frame.minY + frame.height * 0.3)
        try TouchPath.play(from: from, [
            .move(to: CGPoint(x: from.x - 150, y: from.y + 150), over: 0.8), .hold(0.4),
        ])
        let pan = try waitForRestingPan()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = try readScrollPosition()
        attachScreenshot("diagonal-drag")
        XCTAssertGreaterThan(pan.offset, 50, "the diagonal drag didn't pan: \(pan)")
        XCTAssertGreaterThan(rowsAboveTheBottom(after), rowsAboveTheBottom(before), "the diagonal drag didn't scroll the history: \(before) to \(after)")
        XCTAssertTrue(title.label.hasSuffix("window-0"), "the diagonal drag switched windows: \(title.label)")
    }

    /// A diagonal flick glides on both ways after the finger lifts, each way with its own momentum: the same
    /// diagonal drag held at its end moves the window and the history about as far as the finger, and flicked moves
    /// both much further; the window rests within its width.
    @MainActor
    func testADiagonalFlickGlidesOnBothAxes() throws {
        launch(widthPercent: 200, scrollback: 300)
        let range = try waitForPan { $0.maxOffset > 0 }
        _ = try scrollIntoHistory()
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.25))
        /// How far the drag moved the window and the history, once both rest.
        func moved(_ velocity: XCUIGestureVelocity, hold: TimeInterval) throws -> (pan: CGFloat, rows: Int) {
            let pan = try waitForRestingPan(), rows = rowsAboveTheBottom(try readScrollPosition())
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 100)),
                withVelocity: velocity, thenHoldForDuration: hold
            )
            let rested = try waitForRestingPan()
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            return (rested.offset - pan.offset, rowsAboveTheBottom(try readScrollPosition()) - rows)
        }

        let held = try moved(.slow, hold: 0.5)
        XCTAssertGreaterThan(held.pan, 50, "the held diagonal drag didn't pan: \(held)")
        XCTAssertGreaterThan(held.rows, 0, "the held diagonal drag didn't scroll the history: \(held)")
        let flicked = try moved(.fast, hold: 0)
        let rested = try readPan()
        attachScreenshot("diagonal-flick")
        XCTAssertGreaterThan(flicked.pan, held.pan * 1.5, "the window didn't glide on: held \(held), flicked \(flicked)")
        XCTAssertGreaterThan(
            Double(flicked.rows), Double(held.rows) * 1.5, "the history didn't scroll on: held \(held), flicked \(flicked)"
        )
        XCTAssertLessThanOrEqual(rested.offset, range.maxOffset, "the window rested past its right end: \(rested)")
    }

    /// Over 100% a drag has no rails: one down the history that drifts a little sideways scrolls the history and
    /// pans the window by its drift.
    @MainActor
    func testANearlyVerticalDragInTheHistoryPansByItsDrift() throws {
        launch(widthPercent: 200, scrollback: 300)
        _ = try waitForPan { $0.maxOffset > 0 }
        let before = try scrollIntoHistory()

        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: -40, dy: 200)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        let pan = try waitForRestingPan()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = try readScrollPosition()
        attachScreenshot("nearly-vertical-drag-in-the-history")
        XCTAssertGreaterThan(
            rowsAboveTheBottom(after), rowsAboveTheBottom(before), "the mostly vertical drag didn't scroll the history: \(before) to \(after)"
        )
        XCTAssertGreaterThan(pan.offset, 10, "the mostly vertical drag didn't pan by its drift: \(pan)")
    }

    /// Over 100% a drag has no rails: one sideways across the history that drifts down pans the window and scrolls
    /// the history by its drift.
    @MainActor
    func testASidewaysDragScrollsTheHistoryByItsDrift() throws {
        launch(widthPercent: 200, scrollback: 300)
        _ = try waitForPan { $0.maxOffset > 0 }
        let before = try scrollIntoHistory()

        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
        start.press(
            forDuration: 0.05,
            thenDragTo: start.withOffset(CGVector(dx: -200, dy: 50)),
            withVelocity: .slow,
            thenHoldForDuration: 0.3
        )
        let pan = try waitForRestingPan()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let after = try readScrollPosition()
        attachScreenshot("sideways-drag-in-the-history")
        XCTAssertGreaterThan(pan.offset, 100, "the mostly sideways drag didn't pan: \(pan)")
        XCTAssertGreaterThan(
            rowsAboveTheBottom(after), rowsAboveTheBottom(before), "the mostly sideways drag didn't scroll the history: \(before) to \(after)"
        )
    }

    /// At 200%, typing a line past the screen's right edge pans the window just enough to keep the cursor in view.
    @MainActor
    func testTypingPastTheScreensEdgeKeepsTheCursorInView() throws {
        launch(widthPercent: 200, echoesInput: true)
        let columns = try screenColumns()
        _ = try waitForPan { $0.maxOffset > 0 }
        showKeyboard()

        app.typeText(String(repeating: "x", count: columns * 3 / 2))
        let (pan, cursorX) = try waitForCursorInView { $0.offset > 0 }
        attachScreenshot("typing-past-the-edge")
        let width = screenWidth
        XCTAssertGreaterThan(pan.offset, 0, "typing past the screen's edge didn't pan: \(pan)")
        // The cursor in the canvas's points: where it shows plus how far the window is panned.
        let canvasX = cursorX + pan.offset
        XCTAssertGreaterThanOrEqual(canvasX, pan.offset, "the cursor is left of the view: \(cursorX) at \(pan)")
        XCTAssertLessThan(canvasX, pan.offset + width, "the cursor is right of the view: \(cursorX) at \(pan)")
    }

    /// Output alone never pans: with the window at its left edge, a program printing long lines walks the cursor
    /// past the screen's edge and the window stays where the user left it.
    @MainActor
    func testOutputAloneLeavesThePan() throws {
        launch(widthPercent: 200, lineWidth: 240, redraw: "long_line=60")
        _ = try waitForPan { $0.maxOffset > 0 }
        terminal.swipeLeft(velocity: .slow)
        _ = try waitForPan { $0.offset > 0 }
        // A drag on a loaded Mac can stop short, so repeat it until the window is at the left edge.
        var start = try waitForPan { $0.offset > 0 }
        for _ in 0..<4 where start.offset != 0 {
            terminal.swipeRight(velocity: .slow)
            start = try waitForPan(timeout: 4) { $0.offset == 0 }
        }
        XCTAssertEqual(start.offset, 0, "the drag back didn't reach the left edge: \(start)")

        // Two seconds of output, and on until the cursor has been seen past the screen's edge.
        let width = screenWidth
        let shortest = Date().addingTimeInterval(2)
        let longest = Date().addingTimeInterval(10)
        var furthest = -CGFloat.infinity
        var pan = start
        repeat {
            furthest = max(furthest, try readCursorX())
            pan = try readPan()
            if pan.offset != 0 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < longest && (Date() < shortest || furthest < width)
        attachScreenshot("output-alone")
        XCTAssertGreaterThanOrEqual(furthest, width, "the output never took the cursor past the screen's edge")
        XCTAssertEqual(pan.offset, 0, "output alone panned the window: \(pan)")
    }

    /// A key from the toolbar is the user's input too: with the cursor off the screen's right edge and the window
    /// at its left, the key pans the window to show the cursor.
    @MainActor
    func testAToolbarKeyShowsTheCursor() throws {
        launch(widthPercent: 200, echoesInput: true, toolbarKeys: "arrowLeft")
        let columns = try screenColumns()
        _ = try waitForPan { $0.maxOffset > 0 }
        showKeyboard()
        app.typeText(String(repeating: "x", count: columns * 3 / 2))
        _ = try waitForCursorInView { $0.offset > 0 }

        // Back to the left edge by hand, which leaves the cursor off the right of the screen.
        let width = screenWidth
        var pan = try readPan()
        for _ in 0..<4 where pan.offset > 0 {
            terminal.swipeRight(velocity: .slow)
            pan = try waitForPan(timeout: 5) { $0.offset == 0 }
        }
        XCTAssertEqual(pan.offset, 0, "the drags didn't reach the left edge: \(pan)")
        let hidden = try readCursorX()
        XCTAssertGreaterThanOrEqual(hidden, width, "the cursor isn't off the screen's right edge: \(hidden)")

        let arrow = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(arrow.waitForExistence(timeout: 5), "no toolbar key")
        XCTAssertEqual(arrow.label, "Left Arrow")
        arrow.tap()
        let (shown, cursorX) = try waitForCursorInView { $0.offset > 0 }
        attachScreenshot("toolbar-key-shows-the-cursor")
        XCTAssertGreaterThan(shown.offset, 0, "the toolbar key didn't pan: \(shown)")
        XCTAssertGreaterThanOrEqual(cursorX, 0, "the cursor is left of the view: \(cursorX) at \(shown)")
        XCTAssertLessThan(cursorX, width, "the cursor is right of the view: \(cursorX) at \(shown)")
    }

    /// At 200% a table wider than the screen lies whole on the terminal's rows, and panning brings its right end into
    /// view. The simulated table's rows are 96 columns, ending in a marker: the widest that fits the window of every
    /// phone the tests run on at 200% (100 columns on an iPhone 17; the spec's 120 needs a 60-column screen).
    ///
    /// The probes give the rows' text but not what is on screen, so where the marker shows is worked out from the
    /// cursor, which waits at the start of the row after the table, and the window's cell width, its canvas over
    /// its columns.
    @MainActor
    func testATableWiderThanTheScreenIsReadableByPanning() throws {
        let tableColumns = 96
        let marker = "#END#"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_END"] = marker
        launch(widthPercent: 200, lineWidth: tableColumns)
        let columns = try screenColumns()
        XCTAssertGreaterThanOrEqual(2 * columns, tableColumns, "the table doesn't fit the window at 200%")
        XCTAssertLessThan(columns, tableColumns - marker.count, "the marker fits on the screen")
        let start = try waitForPan { $0.maxOffset > 0 }
        XCTAssertEqual(start.offset, 0, "the window isn't shown from its left edge: \(start)")

        // A row of the table on one terminal row, the marker at its end.
        let row = try waitForTopRow { $0.hasSuffix(marker) }
        XCTAssertTrue(row.hasSuffix(marker), "no row of the table ends in its marker: \(row)")
        XCTAssertEqual(row.count, tableColumns, "the table's row isn't whole on one row: \(row)")

        // Where the marker's columns show on the screen, at the pan it is read at.
        let width = screenWidth
        let cellWidth = (start.maxOffset + width) / CGFloat(2 * columns)
        func markerSpan() throws -> ClosedRange<CGFloat> {
            let rowStart = try readCursorX()
            return (rowStart + CGFloat(tableColumns - marker.count) * cellWidth)...(rowStart + CGFloat(tableColumns) * cellWidth)
        }
        let hidden = try markerSpan()
        XCTAssertGreaterThanOrEqual(hidden.lowerBound, width, "the marker shows before any pan: \(hidden)")

        var pan = start
        for _ in 0..<4 where pan.offset < pan.maxOffset {
            terminal.swipeLeft(velocity: .slow)
            pan = try waitForPan(timeout: 5) { $0.offset >= $0.maxOffset }
        }
        let shown = try markerSpan()
        attachScreenshot("table-panned-to-its-right-end")
        XCTAssertEqual(pan.offset, pan.maxOffset, "the drags didn't reach the right edge: \(pan)")
        XCTAssertGreaterThanOrEqual(shown.lowerBound, 0, "the marker is left of the view at \(pan): \(shown)")
        XCTAssertLessThanOrEqual(shown.upperBound, width, "the marker is right of the view at \(pan): \(shown)")
    }

    /// A reconnect builds the terminal's screen again; the wide window comes back where the user panned it, not at
    /// its left edge.
    @MainActor
    func testAReconnectKeepsThePan() throws {
        // The connection drops this long after the attach, once the drag below has panned.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"] = "20"
        launch(widthPercent: 200)
        _ = try waitForPan { $0.maxOffset > 0 }
        terminal.swipeLeft(velocity: .slow)
        let before = try waitForPan { $0.offset > 0 }
        XCTAssertGreaterThan(before.offset, 0, "the drag didn't pan: \(before)")
        XCTAssertFalse(app.descendants(matching: .any)["terminal.status.reconnecting"].exists, "dropped before the drag")

        let reconnecting = app.descendants(matching: .any)["terminal.status.reconnecting"]
        XCTAssertTrue(reconnecting.waitForExistence(timeout: 30), "the connection never dropped")
        XCTAssertTrue(reconnecting.waitForNonExistence(timeout: 30), "the session never reconnected")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let after = try readPan()
        attachScreenshot("after-reconnect")
        XCTAssertEqual(after.maxOffset, before.maxOffset, accuracy: 1, "the reconnected window isn't as wide: \(after)")
        XCTAssertEqual(after.offset, before.offset, accuracy: 1, "the reconnect moved the pan from \(before) to \(after)")
    }

    /// A flick pans on after the finger lifts, as a scroll does: the same 100-point drag pans about that far held at
    /// its end, and much further flicked, and the window comes to rest within its width.
    @MainActor
    func testAFlickKeepsPanningAfterTheFingerLiftsAndRestsWithinTheWindow() throws {
        launch(widthPercent: 200)
        let range = try waitForPan { $0.maxOffset > 0 }
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4))

        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 0)),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        let held = try waitForRestingPan()
        XCTAssertEqual(held.offset, 100, accuracy: 20, "a held drag didn't pan with the finger: \(held)")

        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 0)),
            withVelocity: .fast, thenHoldForDuration: 0
        )
        let lifted = try readPan()
        let rested = try waitForRestingPan()
        attachScreenshot("after-a-flick")
        XCTAssertGreaterThan(
            rested.offset - held.offset, 100 * 1.5, "the flick didn't glide on after the finger lifted: \(held) to \(rested)"
        )
        XCTAssertGreaterThanOrEqual(rested.offset, lifted.offset, "the flick went back after the finger lifted")
        XCTAssertGreaterThanOrEqual(rested.offset, 0, "the window rested past its left end: \(rested)")
        XCTAssertLessThanOrEqual(rested.offset, range.maxOffset, "the window rested past its right end: \(rested)")
    }

    /// Over 100% a pinch zooms a split window's pane, as at the screen's width, and leaves the sideways pan where
    /// it was.
    @MainActor
    func testOverTheScreensWidthAPinchZoomsThePaneAndLeavesThePan() throws {
        launch(widthPercent: 150, splitsTheFirstWindow: true)
        _ = try waitForPan { $0.maxOffset > 0 }
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4))
        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -100, dy: 0)),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
        let before = try waitForRestingPan()
        let width = try readDocument("width")
        XCTAssertGreaterThan(before.offset, 0, "the drag didn't pan: \(before)")

        try pinch(by: 2.5)
        let zoomed = try waitForDocument("width") { $0 > width + 1 }
        let after = try waitForRestingPan()
        attachScreenshot("pinched-over-the-width")
        XCTAssertGreaterThan(zoomed, width + 1, "the pinch didn't zoom the pane: \(width) to \(zoomed)")
        XCTAssertEqual(after.offset, before.offset, accuracy: 1, "the pinch moved the pan from \(before) to \(after)")
    }

    /// A pinch while the window glides sideways stops the glide: two fingers never pan and pinch at once. The same
    /// flick, unpinched, glides much further.
    @MainActor
    func testAPinchDuringAGlideStopsIt() throws {
        launch(widthPercent: 200, splitsTheFirstWindow: true)
        let range = try waitForPan { $0.maxOffset > 0 }
        let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4))
        func flick(_ dx: CGFloat) {
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                withVelocity: .fast, thenHoldForDuration: 0
            )
        }

        flick(-100)
        let free = try waitForRestingPan()
        XCTAssertGreaterThan(free.offset, 100 * 1.5, "the flick didn't glide: \(free)")
        flick(100)
        flick(100)
        let back = try waitForRestingPan()
        XCTAssertEqual(back.offset, 0, accuracy: 1, "the flicks right didn't come back to the left end: \(back)")

        flick(-100)
        try pinch(by: 2.5)
        let pinched = try waitForRestingPan()
        attachScreenshot("pinched-during-a-glide")
        XCTAssertLessThan(
            pinched.offset, free.offset - 50,
            "the pinch didn't stop the glide: it rested at \(pinched), unpinched at \(free) of \(range)"
        )
    }

    /// Panning shows the position bar at the screen's foot, in the home indicator's inset below the toolbar and
    /// never over the terminal's rows, and it fades away once the window rests.
    @MainActor
    func testThePositionBarShowsAtTheScreensFootWhilePanningThenFades() throws {
        launch(widthPercent: 150)
        _ = try waitForPan { $0.maxOffset > 0 }
        let bar = try XCTUnwrap(panUntilThePositionBarShows(), "the position bar didn't show while panning")
        attachScreenshot("position-bar")

        let window = app.windows.firstMatch.frame
        let toolbar = element("terminal.toolbar-key.0").frame
        XCTAssertLessThanOrEqual(bar.maxY, window.maxY, "the bar runs off the screen: \(bar)")
        XCTAssertGreaterThanOrEqual(bar.minY, window.maxY - 34, "the bar isn't at the screen's foot: \(bar) in \(window)")
        XCTAssertGreaterThanOrEqual(bar.minY, toolbar.maxY - 0.5, "the bar runs over the toolbar: \(bar), toolbar \(toolbar)")
        XCTAssertTrue(
            element("terminal.pan.indicator").waitForNonExistence(timeout: 5), "the position bar didn't fade away"
        )
    }

    /// With the keyboard up the screen's foot is the keyboard: the bar runs along its top edge, under the toolbar.
    @MainActor
    func testWithTheKeyboardUpThePositionBarRunsAlongTheKeyboardsTop() throws {
        launch(widthPercent: 150)
        _ = try waitForPan { $0.maxOffset > 0 }
        showKeyboard()
        continuePastKeyboardTutorial()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let bar = try XCTUnwrap(panUntilThePositionBarShows(), "the position bar didn't show while panning")
        attachScreenshot("position-bar-keyboard-up")

        let keyboard = app.keyboards.firstMatch.frame
        let toolbar = element("terminal.toolbar-key.0").frame
        // The keyboard element's top is 17 points under the keyboard's own top on iOS 26 in portrait
        // (`ComposerLayoutChecker.keyboardFrameOffset`).
        XCTAssertLessThanOrEqual(bar.maxY, keyboard.minY + 0.5, "the bar runs over the keyboard: \(bar), \(keyboard)")
        XCTAssertGreaterThanOrEqual(
            bar.maxY, keyboard.minY - 17 - 2, "the bar isn't on the keyboard's top edge: \(bar), \(keyboard)"
        )
        XCTAssertGreaterThanOrEqual(bar.minY, toolbar.maxY - 0.5, "the bar runs over the toolbar: \(bar), toolbar \(toolbar)")
    }

    /// Settings' slider widens the terminal that is open: at its far end the label reads 200% and twice the
    /// screen's columns, and back on the terminal the window runs past the screen.
    @MainActor
    func testTheWidthSliderWidensTheOpenTerminal() throws {
        launch(widthPercent: 100)
        let columns = try screenColumns()
        _ = try waitForPan { $0.maxOffset == 0 }

        openSettingsFromTerminal()
        let slider = app.sliders["settings.terminal-width"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(slider) }, "no terminal width slider in Settings")
        let value = element("settings.terminal-width.value")
        XCTAssertTrue(value.waitForExistence(timeout: 5), "no terminal width label")
        XCTAssertEqual(value.label, "100% \u{00B7} \(columns) columns")

        let widened = "200% \u{00B7} \(2 * columns) columns"
        // A single adjust can land a notch short on a loaded Mac, so nudge the slider until it reads 200%.
        for _ in 0..<4 where !value.label.hasPrefix("200%") {
            slider.adjust(toNormalizedSliderPosition: 1)
            let settled = expectation(for: NSPredicate(format: "label == %@", widened), evaluatedWith: value)
            _ = XCTWaiter().wait(for: [settled], timeout: 2)
        }
        let labelled = expectation(for: NSPredicate(format: "label == %@", widened), evaluatedWith: value)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 5), .completed, "the label reads \(value.label)")
        attachScreenshot("width-slider")

        app.buttons["terminal.settings.done"].tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout: 5), "Settings didn't close")
        let sent = try waitForEvent("clientSize.sent") { $0["cols"] == "\(2 * columns)" }
        XCTAssertEqual(sent["cols"], "\(2 * columns)", "tmux wasn't sent twice the screen's columns")
        let pan = try waitForPan { $0.maxOffset > 0 }
        attachScreenshot("widened-by-the-slider")
        XCTAssertGreaterThan(pan.maxOffset, 0, "the open terminal didn't widen: \(pan)")
    }

    // MARK: Launch

    /// Opens the seeded session on the simulated server, which follows the app's size, at the terminal width
    /// `widthPercent`: `windows` one-pane windows ("window-0" on, then "window-1"), each with `scrollback` lines
    /// `lineWidth` long, which by default run past the widest screen. The panes redraw as `redraw` names
    /// (`VOICEMUX_UI_TEST_TMUX_REDRAW`), print back what they are sent when `echoesInput`, and the toolbar has
    /// `toolbarKeys` when given (`VOICEMUX_UI_TEST_TOOLBAR_KEYS`).
    @MainActor
    private func launch(
        widthPercent: Int, windows: Int = 1, scrollback: Int = 40, lineWidth: Int = 400, redraw: String = "",
        echoesInput: Bool = false, toolbarKeys: String? = nil, splitsTheFirstWindow: Bool = false
    ) {
        let windowList = (0..<windows).map { index in
            let panes = index == 0 && splitsTheFirstWindow ? "0,\(windows)" : "\(index)"
            return #"{"id":\#(index),"index":\#(index),"name":"window-\#(index)","panes":[\#(panes)]}"#
        }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = "[\(windowList.joined(separator: ","))]"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = redraw
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "\(scrollback)"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"] = "\(lineWidth)"
        if echoesInput { app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ECHO"] = "1" }
        if let toolbarKeys { app.launchEnvironment["VOICEMUX_UI_TEST_TOOLBAR_KEYS"] = toolbarKeys }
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

    /// Brings the keyboard up for typing into the terminal.
    @MainActor
    private func showKeyboard() {
        guard !app.keyboards.firstMatch.exists else { return }
        let button = app.buttons["terminal.keyboard"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no keyboard button")
        button.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard didn't come up")
    }

    /// Opens Settings from the terminal's navigation, over the open session.
    @MainActor
    private func openSettingsFromTerminal() {
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no terminal navigation")
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2), "no Settings on the servers")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5), "Settings didn't open")
    }

    // MARK: Instruments

    private var screenWidth: CGFloat { app.windows.firstMatch.frame.width }

    /// The screen's columns at 100%, from the size policy.
    @MainActor
    private func screenColumns() throws -> Int {
        let policy = try waitForEvent("clientSize.policy")
        let columns = try XCTUnwrap(policy["cols"].flatMap(Int.init), "the policy has no columns")
        XCTAssertGreaterThan(columns, 0)
        return columns
    }

    /// `cursorX` of `terminal.pane.document`: the cursor's left edge on the screen, -1 with none shown.
    @MainActor
    private func readCursorX() throws -> CGFloat {
        try readDocument("cursorX")
    }

    /// One field of `terminal.pane.document`, the focused pane's.
    @MainActor
    private func readDocument(_ key: String) throws -> CGFloat {
        let probe = element("terminal.pane.document")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no pane document probe")
        let text = try XCTUnwrap(probe.value as? String, "the pane document probe has no value")
        let field = text.split(separator: ";").first { $0.hasPrefix(key + "=") }
        let value = try XCTUnwrap(field.flatMap { Double($0.dropFirst(key.count + 1)) }, "no \(key) in \(text)")
        return CGFloat(value)
    }

    /// The focused pane's top rows from `terminal.pane.rows` (its first line is the scroll state), until one
    /// `matches` or `timeout` passes; that row, or the first when none matches.
    @MainActor
    private func waitForTopRow(timeout: TimeInterval = 15, where matches: (String) -> Bool) throws -> String {
        let probe = element("terminal.pane.rows")
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "no pane rows probe")
        let deadline = Date().addingTimeInterval(timeout)
        var rows: [String] = []
        repeat {
            let text = try XCTUnwrap(probe.value as? String, "the pane rows probe has no value")
            rows = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().map(String.init)
            if let row = rows.first(where: matches) { return row }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        return rows.first ?? ""
    }

    /// Reads the pan and the cursor until the pan `matches` and the cursor's left edge is on the screen, or returns
    /// the last reads once `timeout` passes.
    @MainActor
    private func waitForCursorInView(
        timeout: TimeInterval = 15, where matches: (Pan) -> Bool
    ) throws -> (pan: Pan, cursorX: CGFloat) {
        let deadline = Date().addingTimeInterval(timeout)
        let width = screenWidth
        var pan = try readPan()
        var cursorX = try readCursorX()
        while !(matches(pan) && cursorX >= 0 && cursorX < width), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            pan = try readPan()
            cursorX = try readCursorX()
        }
        return (pan, cursorX)
    }

    /// Drags sideways until the position bar is seen, and returns its frame then; nil if it never shows. The bar
    /// stays for under a second after the pan changes, and a lookup under load can take that long, so the drags
    /// alternate until one is followed by a sighting of the bar.
    @MainActor
    private func panUntilThePositionBarShows() -> CGRect? {
        let bar = element("terminal.pan.indicator")
        for attempt in 0..<6 {
            let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            let dx: CGFloat = attempt.isMultiple(of: 2) ? -100 : 100
            start.press(
                forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                withVelocity: .slow, thenHoldForDuration: 0
            )
            if bar.exists { return bar.frame }
        }
        return nil
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }

    /// The rows above the bottom in a `terminal.scroll.position` value: how far up the history the pane is.
    private func rowsAboveTheBottom(_ position: String) -> Int {
        position.split(separator: "/").first.flatMap { Int($0) } ?? 0
    }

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

    /// Reads `terminal.pane.document`'s `key` until `matches` holds, or returns the last read after `timeout`.
    @MainActor
    private func waitForDocument(
        _ key: String, timeout: TimeInterval = 10, where matches: (CGFloat) -> Bool
    ) throws -> CGFloat {
        let deadline = Date().addingTimeInterval(timeout)
        var value = try readDocument(key)
        while !matches(value), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            value = try readDocument(key)
        }
        return value
    }

    /// Reads the pan until two reads half a second apart agree, the window at rest.
    @MainActor
    private func waitForRestingPan(timeout: TimeInterval = 10) throws -> Pan {
        let deadline = Date().addingTimeInterval(timeout)
        var previous = try readPan()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            let next = try readPan()
            if next.offset == previous.offset { return next }
            previous = next
        }
        return previous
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

    /// One line of `terminal.log.events`: its number, its event and its fields.
    struct Event {
        let number: Int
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
            guard words.count >= 2, let number = Int(words[0]) else { return nil }
            var fields: [String: String] = [:]
            for word in words.dropFirst(2) {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            return Event(number: number, name: words[1], fields: fields)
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

    /// The row height the terminal draws at, once it has held for 1 s (a pinch's size is drawn, then sent to tmux).
    @MainActor
    private func settledCellHeight() throws -> CGFloat {
        var last = try readDocument("cellHeight")
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let now = try readDocument("cellHeight")
            if now == last { return now }
            last = now
        }
        return last
    }

    /// Two fingers on the terminal's middle, one above the other, moving apart (`scale` over 1) or together, as
    /// XCUITest's own pinch doesn't reach the terminal's pinch in the simulator.
    @MainActor
    /// Two fingers spread (or close) by `scale`; `holdingHalfway`, when above 0, holds them that long halfway.
    private func pinch(by scale: CGFloat, holdingHalfway: TimeInterval = 0) throws {
        let frame = terminal.frame
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        let start: CGFloat = scale > 1 ? 50 : 150
        let end = start * scale
        let halfway = (start + end) / 2
        let fingers = [-1.0, 1.0].map { side -> TouchPath.Touch in
            let moves: [TouchPath.Segment] = holdingHalfway > 0
                ? [
                    .move(to: CGPoint(x: middle.x, y: middle.y + side * halfway), over: 0.3),
                    .hold(holdingHalfway),
                    .move(to: CGPoint(x: middle.x, y: middle.y + side * end), over: 0.3),
                ]
                : [.move(to: CGPoint(x: middle.x, y: middle.y + side * end), over: 0.6)]
            return TouchPath.Touch(
                start: CGPoint(x: middle.x, y: middle.y + side * start), segments: [.hold(0.1)] + moves + [.hold(0.2)]
            )
        }
        try TouchPath.play(fingers)
    }

    /// The newest event's number, to count those after it.
    @MainActor
    private func lastEventNumber() throws -> Int {
        try readEvents().last?.number ?? 0
    }

    @MainActor
    private func eventCount(_ name: String, after number: Int) throws -> Int {
        try readEvents().filter { $0.number > number && $0.name == name }.count
    }

    /// Settings' "Pinch to resize text" switch, on screen.
    @MainActor
    private func pinchResizesTextSwitch() -> XCUIElement {
        let toggle = app.switches["settings.pinch-resizes-text"]
        XCTAssertTrue(revealInSettings(toggle), "no Pinch to resize text in Settings")
        return toggle
    }

    @MainActor
    private func closeSettings() {
        app.buttons["terminal.settings.done"].tap()
        XCTAssertTrue(settingsForm.waitForNonExistence(timeout: 5), "Settings didn't close")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
