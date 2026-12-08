import XCTest

/// The layout checker on the live app: a clean terminal composer keeps every invariant at each step, so the
/// checker's references (the keyboard's top, the home indicator's, the cursor's row, the spelling row) match what
/// the app draws on iOS 26.3 and 18.6. On `VoiceMuxAppUITests` for its keyboard helpers.
extension VoiceMuxAppUITests {
    @MainActor
    func testTheCheckerPassesOnACleanTerminalComposer() {
        launchSimulatedTerminalForLayout()
        var mark = layoutMark()
        assertLayoutInvariants(
            .terminal, after: "launched", since: mark,
            expect: LayoutExpectations(composerOpen: false, keyboardUp: false, terminalAtBottom: true)
        )

        openTerminalComposer()
        assertLayoutInvariants(
            .terminal, after: "composer_open", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: false, terminalAtBottom: true)
        )

        mark = layoutMark()
        focusComposer(.terminal)
        assertLayoutInvariants(
            .terminal, after: "keyboard_up", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: true)
        )

        mark = layoutMark()
        let field = composerField(.terminal)
        field.typeText("echo hello")
        XCTAssertEqual(field.value as? String, "echo hello")
        assertLayoutInvariants(
            .terminal, after: "typed_one_line", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: true)
        )

        // A misspelling tapped: the spelling row comes up between the composer and the keys, and the composer
        // lifts by the row's height (bug B, fixed by perf-31's 5dbf4009).
        field.typeText(" refacter ")
        let flagged = app.descendants(matching: .any)["terminal.composer.spelling.flagged"]
        XCTAssertTrue(flagged.waitForValue("refacter", timeout: 5), "underlined \(flagged.value ?? "")")
        mark = layoutMark()
        tapCharacter(13, in: field)
        let firstGuess = app.buttons["terminal.composer.spelling.guess.0"]
        // Now and then the tap selects the word and iOS shows its own replacements over it instead (1 run in 3 on
        // iOS 26.3): a second tap puts the caret back in the word, which brings up the row.
        if !firstGuess.waitForExistence(timeout: 3) { tapCharacter(13, in: field) }
        XCTAssertTrue(firstGuess.waitForExistence(timeout: 3), "no spelling row")
        assertLayoutInvariants(
            .terminal, after: "spelling_row", since: mark,
            expect: LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: true)
        )
    }
}
