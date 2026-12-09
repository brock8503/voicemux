import XCTest

/// The terminal's viewport around the composer and the keyboard, with the pane scrolled up: opening the composer,
/// the keyboard coming and going, typing, ↓, a drag to the end, a pane switch and a rotation, each followed by the
/// layout checker (`assertLayoutInvariants`). The simulated server has two panes, 600 lines of history and a
/// spinner redrawing 12 times a second, and follows the client's size, so a resize would show in the log.
///
/// The viewport's move count (`unheld=` on `terminal.pane.rows`) is checked around app-driven steps only: never
/// across the swipe that scrolls the pane up, a drag, or a pane switch.
///
/// On `VoiceMuxAppUITests` for its keyboard and pane helpers.
@MainActor
extension VoiceMuxAppUITests {
    /// Bug D (scroll-02 and perf-31): opening the composer while scrolled up takes the viewport through several
    /// positions. The composer opens, then takes the keyboard, and the viewport moves once at most for each.
    func testOpeningTheComposerWhileScrolledUpMovesOnce() throws {
        launchScrolledUpPanes()

        var mark = layoutMark()
        openTerminalComposer()
        assertLayoutInvariants(
            .terminal, after: "composer_open_scrolled_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: false, terminalAtBottom: false, allowedViewportMoves: 1
            )
        )

        mark = layoutMark()
        focusComposer(.terminal)
        assertLayoutInvariants(
            .terminal, after: "composer_keyboard_up_scrolled_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: false, allowedViewportMoves: 1
            )
        )
    }

    /// perf-31's first ask, with the keyboard steps and typing while scrolled up. The terminal's own keyboard sends a
    /// scrolled-up pane to its cursor in one move (053d9754). Scrolled up again with the keyboard down, the rows the
    /// user scrolled to stay at the top while the composer and its keyboard rise (one intended move at most), and
    /// nothing after it (keyboard down and up with the composer open, typing two lines) moves the viewport at all.
    func testTheScrolledUpTopRowsStayPutAsTheKeyboardAndComposerRise() throws {
        launchScrolledUpPanes()

        var mark = layoutMark()
        showKeyboardFromToolbar()
        assertLayoutInvariants(
            .terminal, after: "keyboard_up_scrolled_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: false, keyboardUp: true, terminalAtBottom: true, allowedViewportMoves: 1
            )
        )

        hideKeyboardIfPresent()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down before scrolling up again", timeout: 5))
        scrollPaneUp()
        let before = try readRows()
        mark = layoutMark()
        openTerminalComposer()
        focusComposer(.terminal)
        assertLayoutInvariants(
            .terminal, after: "composer_up_scrolled_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: false, allowedViewportMoves: 1
            )
        )
        let composerUp = try readRows()
        XCTAssertEqual(composerUp.rows, before.rows, "the composer moved the top rows: \(before) -> \(composerUp)")
        XCTAssertLessThanOrEqual(
            composerUp.unheld - before.unheld, 1,
            "the keyboard and composer moved the viewport more than once: \(before) -> \(composerUp)"
        )

        mark = layoutMark()
        dragComposerGrabber()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down scrolled up", timeout: 5))
        assertLayoutInvariants(
            .terminal, after: "composer_keyboard_down_scrolled_up", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: false, terminalAtBottom: false)
        )

        mark = layoutMark()
        focusComposer(.terminal)
        assertLayoutInvariants(
            .terminal, after: "composer_keyboard_up_again_scrolled_up", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: false)
        )

        mark = layoutMark()
        let field = composerField(.terminal)
        field.typeText("first line\nsecond line")
        XCTAssertEqual(field.value as? String, "first line\nsecond line")
        assertLayoutInvariants(
            .terminal, after: "typed_two_lines_scrolled_up", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: false)
        )
        let typed = try readRows()
        XCTAssertEqual(typed.rows, before.rows, "the keyboard steps and typing moved the top rows: \(before) -> \(typed)")
    }

    /// Bug C (scroll-02): with the composer up, ↓ shows the bottom and then snaps back to the old place. After the
    /// tap the pane is at its last row (`offset == maxRow`), ↓ is gone, and no `redraw.place` or `anchor.*` event
    /// follows, also a few seconds later.
    func testTheJumpToBottomWithTheComposerUpStaysAtTheBottom() throws {
        let button = launchScrolledUpPanes()
        openTerminalComposer()
        focusComposer(.terminal)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let mark = layoutMark()
        XCTAssertTrue(button.waitForExistence(timeout: 3), "↓ went away when the composer came up")
        button.tap()
        // The snap-back in the user's video came 0.7 s after the bottom showed.
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        assertLayoutInvariants(
            .terminal, after: "jump_to_bottom_composer_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: true, allowedViewportMoves: 1,
                forbidsSnapBack: true
            )
        )
        let gone = button.waitForNonExistence(timeout: 2)
        XCTAssertTrue(gone, "↓ stayed after the jump to the bottom: \(String(describing: try? readRows()))")
    }

    /// perf-31's second ask: with the composer up, dragging the pane to its end lands on its last row
    /// (`offset == maxRow`) and ↓ goes.
    func testADragToTheEndWithTheComposerUpReachesTheBottom() throws {
        let button = launchScrolledUpPanes()
        openTerminalComposer()
        focusComposer(.terminal)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let mark = layoutMark()
        try dragToTheEnd()
        assertLayoutInvariants(
            .terminal, after: "drag_to_end_composer_up", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: true, allowedViewportMoves: nil
            )
        )
        let gone = button.waitForNonExistence(timeout: 2)
        XCTAssertTrue(gone, "↓ stayed after a drag to the end: \(String(describing: try? readRows()))")
    }

    /// A rotation with the composer and keyboard up while scrolled up, and back: the pane stays scrolled up and the
    /// composer sits on the keyboard each way (the rotation may resize the pane). Then a switch to the other pane
    /// with the composer open: the composer stays, and the new pane, at its bottom, shows its cursor above it.
    func testRotatingAndSwitchingPanesWithTheComposerOpen() throws {
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchScrolledUpPanes()
        openTerminalComposer()
        focusComposer(.terminal)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            let mark = layoutMark()
            XCUIDevice.shared.orientation = orientation
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            assertLayoutInvariants(
                .terminal, after: "rotated_\(name)_scrolled_up", since: mark,
                expect: LayoutExpectations(
                    composerOpen: true, keyboardUp: true, terminalAtBottom: false, allowedViewportMoves: nil,
                    forbidsTmuxResize: false
                )
            )
        }

        let mark = layoutMark()
        let before = try readRows()
        goToPane(at: 1)
        let switched = try waitForRows { $0.isAtBottom && $0 != before }
        XCTAssertTrue(switched.isAtBottom, "the other pane didn't show at its bottom: \(switched)")
        assertLayoutInvariants(
            .terminal, after: "pane_switch_composer_open", since: mark,
            expect: LayoutExpectations(
                composerOpen: true, keyboardUp: true, terminalAtBottom: true, allowedViewportMoves: nil
            )
        )
    }

    // MARK: Helpers

    /// The two-pane spinner session, keyboard down, pane 0 scrolled up so ↓ shows; returns ↓.
    ///
    /// The two panes sit side by side, pane 0 on the left (192 pt of the 402 pt screen on an iPhone 17 Pro), so a
    /// swipe at the screen's middle lands on the split and never moves pane 0 (sets=0). Up to three press-drags
    /// run down the middle of pane 0, from 30% to 80% of the screen's height, until the pane leaves its bottom.
    @discardableResult
    private func launchScrolledUpPanes(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        launchSimulatedTerminalForLayout(scrollback: 600, redraw: "spinner_fps=12", panes: [0, 1])
        return scrollPaneUp(file: file, line: line)
    }

    /// Scrolls the focused pane up from its bottom with press-drags and waits for ↓; returns ↓.
    @discardableResult
    private func scrollPaneUp(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let screen = app.otherElements["terminal.screen"].firstMatch.frame
        let x = focusedPaneMidX()
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: x, dy: screen.minY + screen.height * 0.3))
        let end = origin.withOffset(CGVector(dx: x, dy: screen.minY + screen.height * 0.8))
        for _ in 0..<3 {
            start.press(forDuration: 0.05, thenDragTo: end)
            if (try? waitForRows { !$0.isAtBottom })?.isAtBottom == false { break }
        }
        let button = app.buttons["terminal.scrollToBottom"]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "scrolling up did not show ↓", file: file, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let rows = try? readRows()
        XCTAssertFalse(rows?.isAtBottom ?? true, "the drags didn't scroll the pane up: \(String(describing: rows))",
                       file: file, line: line)
        return button
    }

    /// The middle of the focused pane across the screen, from `terminal.pane.document`'s `surfaceX` and `width`
    /// (pane 0 is the left one when two sit side by side); the screen's middle if the probe can't be read.
    private func focusedPaneMidX() -> CGFloat {
        let text = app.descendants(matching: .any)["terminal.pane.document"].firstMatch.value as? String ?? ""
        let screen = app.otherElements["terminal.screen"].firstMatch.frame
        guard let document = PaneDocumentProbe(text), let width = document["width"] else { return screen.midX }
        return screen.minX + CGFloat(document["surfaceX"] ?? 0) + CGFloat(width) / 2
    }

    /// The keyboard from the toolbar's keyboard button, with the composer closed.
    private func showKeyboardFromToolbar(file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no keyboard button", file: file, line: line)
        toggle.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "the keyboard didn't come up", file: file, line: line)
        continuePastKeyboardTutorial()
    }

    /// Drags the pane toward its end until a drag moves it no further, as a person drags to the bottom. The drags
    /// run down the middle of the focused pane, over its rows above the composer: the screen's middle is under the
    /// composer and the keyboard.
    private func dragToTheEnd(file: StaticString = #filePath, line: UInt = #line) throws {
        let composerTop = app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch.frame.minY
        XCTAssertGreaterThan(composerTop, 200, "no room above the composer to drag in", file: file, line: line)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = focusedPaneMidX()
        let start = origin.withOffset(CGVector(dx: x, dy: composerTop - 40))
        let end = origin.withOffset(CGVector(dx: x, dy: 120))
        var previous = try readRows()
        for _ in 0..<12 {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            let next = try readRows()
            if next.offset == previous.offset { return }
            previous = next
        }
    }

    private func readRows(file: StaticString = #filePath, line: UInt = #line) throws -> PaneRowsProbe {
        let probe = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        let text = probe.value as? String ?? ""
        return try XCTUnwrap(PaneRowsProbe(text), "unreadable terminal.pane.rows: \(text)", file: file, line: line)
    }

    /// The rows probe once `condition` holds, or as it is after 5 s.
    private func waitForRows(_ condition: (PaneRowsProbe) -> Bool) throws -> PaneRowsProbe {
        let deadline = Date().addingTimeInterval(5)
        var rows = try readRows()
        while !condition(rows), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            rows = try readRows()
        }
        return rows
    }
}
