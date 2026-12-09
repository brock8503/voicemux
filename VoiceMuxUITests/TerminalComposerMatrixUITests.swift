import XCTest

/// The terminal's composer with the pane at its bottom, through the keyboard, typing, growth, attachments, the
/// spelling row, the grabber, sending and turning the phone, each step followed by the layout checker
/// (`assertLayoutInvariants`). The simulated server has a pane with scrollback and follows the client's size (an
/// empty `VOICEMUX_UI_TEST_TMUX_REDRAW`), so a resize from any keyboard, composer or spelling step would show in
/// the log.
///
/// Bugs A and B (perf-31) are fixed on main by 5dbf4009, so their tests assert plainly: they keep the names perf-31
/// was given.
///
/// On `VoiceMuxAppUITests` for its keyboard and paste helpers.
@MainActor
extension VoiceMuxAppUITests {
    /// The keyboard with the composer closed, then the composer opened, focused, typed in, its keyboard hidden by
    /// a drag down on the grabber, brought back by a drag up on it, hidden by a fast swipe down on it, a command sent and the composer
    /// closed.
    func testTheComposerKeepsItsPlaceThroughTheKeyboardTypingAndSending() {
        launchPortraitForLayout()
        let keyboardButton = app.buttons["terminal.keyboard"]

        var mark = layoutMark()
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 5), "no keyboard button")
        keyboardButton.tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "the toolbar's button brought no keyboard")
        continuePastKeyboardTutorial()
        check("keyboard_up_composer_closed", mark, composerOpen: false, keyboardUp: true)

        mark = layoutMark()
        keyboardButton.tap()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down composer closed", timeout: 5))
        check("keyboard_down_composer_closed", mark, composerOpen: false, keyboardUp: false)

        mark = layoutMark()
        openTerminalComposer()
        check("composer_open_keyboard_down", mark, composerOpen: true, keyboardUp: false)

        mark = layoutMark()
        focusComposer(.terminal)
        check("composer_keyboard_up", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        let field = composerField(.terminal)
        field.typeText("echo composer matrix")
        XCTAssertEqual(field.value as? String, "echo composer matrix")
        check("typed_one_line", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        field.typeText("\nsecond line")
        check("typed_two_lines", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        dragComposerGrabber()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down by the grabber", timeout: 5))
        check("keyboard_down_by_grabber", mark, composerOpen: true, keyboardUp: false)

        mark = layoutMark()
        let grabberCenter = grabber().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grabberCenter.press(forDuration: 0.05, thenDragTo: grabberCenter.withOffset(CGVector(dx: 0, dy: -60)))
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "a drag up on the grabber brought no keyboard")
        check("keyboard_up_by_grabber", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        let grabberTop = grabber().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grabberTop.press(
            forDuration: 0.01, thenDragTo: grabberTop.withOffset(CGVector(dx: 0, dy: 120)), withVelocity: .fast,
            thenHoldForDuration: 0
        )
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down by a swipe", timeout: 5))
        check("keyboard_down_by_swipe", mark, composerOpen: true, keyboardUp: false)

        focusComposer(.terminal)
        // The draft goes to the shell, which prints it: the pane may move with its own output, so moves aren't
        // counted, but it stays at its bottom with the cursor above the composer.
        mark = layoutMark()
        let send = app.buttons["terminal.composer.send"]
        XCTAssertTrue(send.isHittable, "send can't be tapped")
        send.tap()
        XCTAssertTrue(field.waitForValue("", timeout: 5), "the draft stayed after send: \(field.value ?? "")")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        check("sent", mark, composerOpen: true, keyboardUp: true, allowedViewportMoves: nil)

        mark = layoutMark()
        closeComposer()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "the composer didn't close")
        check("composer_closed", mark, composerOpen: false, keyboardUp: false)
    }

    /// Bug A (perf-31): a tall composer kept growing down under the keyboard, its send row behind the keys. It
    /// grows line by line to ten lines (its field stops at six and scrolls inside, the composer's frame no longer
    /// changing), then takes two pictures, standing on the keyboard throughout.
    func testATallComposerKeepsItsSendRowAboveTheKeyboard() {
        launchPortraitForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)
        let bounds = app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch

        var sixLines = CGRect.null
        for line in 1...10 {
            let mark = layoutMark()
            field.typeText(line == 1 ? "line 1" : "\nline \(line)")
            check("typed_\(line)_lines", mark, composerOpen: true, keyboardUp: true)
            if line == 6 { sixLines = bounds.frame }
        }
        XCTAssertEqual(
            bounds.frame, sixLines, "the composer kept growing past six lines: \(sixLines) -> \(bounds.frame)"
        )
        XCTAssertEqual((field.value as? String)?.components(separatedBy: "\n").count, 10, "\(field.value ?? "")")

        let mark = layoutMark()
        pasteSolidPicture(.red, into: field)
        pasteSolidPicture(.blue, into: field)
        let chips = app.buttons.matching(NSPredicate(format: "label == %@", "Preview Pasted image"))
        XCTAssertTrue(waitForCount(of: chips, toBe: 2, timeout: 10), "the two pictures didn't show: \(chips.count)")
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 3), "pasting dropped the keyboard")
        check("two_attachments_ten_lines", mark, composerOpen: true, keyboardUp: true)
    }

    /// Bug B (perf-31): the spelling row drew over the composer's bottom row, the composer lifting less than the
    /// row's height. A misspelling typed, tapped (the row between the composer and the keys), the row scrolled
    /// sideways, and a guess picked (the row gone, the word replaced).
    func testTheSpellingRowSitsBetweenTheComposerAndTheKeys() {
        launchPortraitForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)

        var mark = layoutMark()
        // teh away from the caret: a tap next to the caret's word (at the draft's end) showed no row at times.
        field.typeText("so teh please refacter ")
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh refacter", timeout: 5), "underlined \(flagged.value ?? "")")
        check("misspelling_typed", mark, composerOpen: true, keyboardUp: true)

        // "teh" has more guesses than fit across, so the row scrolls.
        mark = layoutMark()
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        tapCharacter(4, in: field)
        if !firstGuess.waitForExistence(timeout: 3) { tapCharacter(4, in: field) }
        XCTAssertTrue(
            firstGuess.waitForExistence(timeout: 3),
            "tapping teh showed no spelling row: field \(field.frame) \(field.value ?? "") flagged \(flagged.value ?? "")"
        )
        check("spelling_row_shown", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        let fourth = app.buttons["terminal.composer.spelling.guess.3"]
        XCTAssertTrue(fourth.exists, "fewer than four guesses for teh")
        let before = fourth.frame
        firstGuess.swipeLeft()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertLessThan(fourth.frame.minX, before.minX - 1, "the row didn't scroll: \(before) -> \(fourth.frame)")
        check("spelling_row_scrolled", mark, composerOpen: true, keyboardUp: true)

        mark = layoutMark()
        let pick = fourth.isHittable ? fourth : firstGuess
        let label = pick.label
        let replacement = String(label.dropFirst("Replace with ".count))
        XCTAssertTrue(label.hasPrefix("Replace with "), "a guess labelled \(label)")
        pick.tap()
        XCTAssertTrue(firstGuess.waitForNonExistence(timeout: 3), "the row stayed up after a pick")
        let replaced = NSPredicate { element, _ in
            let value = (element as? XCUIElementAttributes)?.value as? String ?? ""
            return value.hasPrefix("so \(replacement) please") && !value.contains("teh")
        }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: replaced, object: field)], timeout: 3), .completed,
            "teh wasn't replaced by \(replacement): \(field.value ?? "")"
        )
        check("spelling_guess_picked", mark, composerOpen: true, keyboardUp: true)
    }

    /// The composer open with the keyboard up, turned to landscape, a misspelling's row shown there, and turned
    /// back. Turning may resize the pane; the spelling steps may not.
    func testTurningWithTheComposerAndKeyboardUp() {
        launchPortraitForLayout()
        openTerminalComposer()
        focusComposer(.terminal)
        let field = composerField(.terminal)
        field.typeText("teh")
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        // NEW (iOS 26.3, 5dbf4009): in landscape the agent's orb (716, 73, 44x46) sits over the terminal's last
        // rows above the composer (its top 130; the rows start at 67.7), so the cursor's row (ending at 101.7)
        // is under the orb's top: no row can show above it.
        let orb = "NEW: landscape: the agent's orb covers the terminal's last rows above the composer"
        var mark = layoutMark()
        turn(to: .landscapeLeft)
        check(
            "turned_landscape", mark, composerOpen: true, keyboardUp: true, allowedViewportMoves: nil,
            forbidsTmuxResize: false, known: [.cursorVisible: orb]
        )

        mark = layoutMark()
        // A word after it leaves the caret away from teh. A tap puts the caret on a word's edge, and with the caret
        // already on that edge (just after "teh ") the tap moves nothing and iOS opens its edit menu instead: so the
        // row never came on iOS 26.4 and 18.6 (gate of 179715b2).
        field.typeText(" now")
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("teh", timeout: 5), "underlined \(flagged.value ?? "")")
        // The field's first line, at the composer's fixed character width: the middle of teh's second letter.
        let word = field.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 4 + Self.matrixCharacterWidth * 1.5, dy: field.frame.height / 2))
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        word.tap()
        if !firstGuess.waitForExistence(timeout: 3) { word.tap() }
        XCTAssertTrue(
            firstGuess.waitForExistence(timeout: 3),
            "tapping teh showed no spelling row in landscape: field \(field.frame) \(field.value ?? "")"
        )
        // NEW (iOS 26.3, on 598d3602's slim landscape row), in about half the runs: the app still lifts the composer
        // by the 58 pt portrait row, so its keyboard edge is 180 and the composer's bottom 182, while the 39 pt
        // row's top is 199: a 17 pt gap under the composer. In the other runs the composer sits on the row. (Gate
        // #8, the composer short of the row on iOS 18.6, was fixed by that commit.)
        let gap = "NEW: landscape: the composer sometimes stands 17 pt above the slim spelling row"
        check(
            "spelling_row_landscape", mark, composerOpen: true, keyboardUp: true, known: [.cursorVisible: orb],
            tolerated: [.composerSitsOnKeyboard: gap, .keyboardReferenceAgrees: gap]
        )

        mark = layoutMark()
        field.typeText("x")
        XCTAssertTrue(firstGuess.waitForNonExistence(timeout: 3), "typing left the row up")
        check("spelling_row_closed_landscape", mark, composerOpen: true, keyboardUp: true, known: [.cursorVisible: orb])

        mark = layoutMark()
        turn(to: .portrait)
        check("turned_portrait", mark, composerOpen: true, keyboardUp: true, allowedViewportMoves: nil, forbidsTmuxResize: false)
    }

    /// A program that hides the terminal's cursor and draws its own input line (the user's report of 2026-12-08:
    /// a pane whose input row, mode line and status line stayed under the keyboard, out of reach of a scroll): its
    /// frames show no cursor, so its lowest drawn row must clear the keyboard and the composer, as a cursor's would.
    func testAProgramThatDrawsItsOwnCursorKeepsItsBottomRowsAboveTheKeyboard() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchSimulatedTerminalForLayout(redraw: "ink_live=6,ink_stream=1,ink_hidden_cursor")

        var mark = layoutMark()
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 8), "the keyboard didn't come up")
        continuePastKeyboardTutorial()
        check("keyboard_up_own_cursor", mark, composerOpen: false, keyboardUp: true, allowedViewportMoves: nil)

        hideKeyboardIfPresent()
        XCTAssertNotNil(waitForKeyboardPresence(false, label: "keyboard down before the composer", timeout: 5))
        mark = layoutMark()
        openTerminalComposer()
        focusComposer(.terminal)
        check("composer_up_own_cursor", mark, composerOpen: true, keyboardUp: true, allowedViewportMoves: nil)
    }

    // MARK: Helpers

    /// One character of the composer's monospaced font at its default size: a portrait field 364 pt wide holds 46.
    private static let matrixCharacterWidth: CGFloat = 364.0 / 46

    /// The checker after a step with the pane at its bottom.
    private func check(
        _ step: String, _ mark: LayoutMark, composerOpen: Bool, keyboardUp: Bool, allowedViewportMoves: Int? = 0,
        forbidsTmuxResize: Bool = true, known: [LayoutInvariant: String] = [:],
        tolerated: [LayoutInvariant: String] = [:],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        assertLayoutInvariants(
            .terminal, after: step, since: mark,
            expect: LayoutExpectations(
                composerOpen: composerOpen, keyboardUp: keyboardUp, terminalAtBottom: true,
                allowedViewportMoves: allowedViewportMoves, forbidsTmuxResize: forbidsTmuxResize,
                knownFailures: known, toleratedFailures: tolerated
            ),
            file: file, line: line
        )
    }

    private func grabber() -> XCUIElement {
        let grabber = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 3), "no composer grabber")
        return grabber
    }

    /// The phone upright, put back upright after the test, and the layout launch.
    private func launchPortraitForLayout() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        launchSimulatedTerminalForLayout()
    }

    /// Turns the phone with the keyboard up and waits for the app's window to turn and the keyboard to return.
    private func turn(to orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let wantsLandscape = orientation.isLandscape
        let deadline = Date().addingTimeInterval(5)
        while (app.frame.width > app.frame.height) != wantsLandscape, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(app.frame.width > app.frame.height, wantsLandscape, "the app didn't turn: \(app.frame)",
                       file: file, line: line)
        XCTAssertTrue(waitForSoftwareKeyboardOnScreen(timeout: 5), "the keyboard went away on turning",
                      file: file, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }
}
