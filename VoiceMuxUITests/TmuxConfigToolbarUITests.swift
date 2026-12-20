import XCTest

/// The server's tmux options define the toolbar: its keys and aliases, labelled as tmux labels them, in place of
/// the built-in keys. Tapping an alias sends its keys to the focused pane, or puts its text in the composer.
final class TmuxConfigToolbarUITests: VoiceMuxUITestCase {
    private func launchWithTmuxOptions(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = data.map { String(decoding: $0, as: UTF8.self) }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        launchSeededSimulatorTerminal()
    }

    private func key(_ index: Int) -> XCUIElement {
        app.buttons["terminal.toolbar-key.\(index)"]
    }

    /// What the simulated tmux server has been sent for its panes, control characters escaped (`\r`).
    private var receivedInput: XCUIElement {
        app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
    }

    private func waitForReceivedInput(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(receivedInput.waitToExist(timeout: 5), "no received-input probe", file: file, line: line)
        let matches = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: receivedInput)
        if XCTWaiter().wait(for: [matches], timeout: 5) != .completed {
            XCTFail(
                "tmux received \(String(describing: receivedInput.value)), not \(expected)",
                file: file, line: line
            )
        }
    }

    private func saveScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A tmux menu sits on the toolbar as one item; it opens a dropdown of its aliases, and tapping one sends it to
    /// the focused pane as the toolbar's own alias items do.
    func testTmuxMenuOpensAndRunsAnEntry() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @git",
            "@voicemux-menu-git": #"label=git items="@status - @diff""#,
            "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
            "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        ])

        let git = key(1)
        XCTAssertTrue(git.waitToExist(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "git"), evaluatedWith: git)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no git menu")

        git.tap()
        let diff = app.buttons["diff"]
        XCTAssertTrue(diff.waitToExist(timeout: 5), "the menu didn't open")
        XCTAssertTrue(app.buttons["status"].exists)
        saveScreenshot(named: "toolbar-menu-open")

        diff.tap()
        waitForReceivedInput(#"git diff\r"#)
    }

    /// With the software keyboard up, a tmux menu's dropdown draws above the keyboard, not under it: every entry
    /// can be tapped, and tapping one runs it.
    func testTmuxMenuOpensAboveTheKeyboard() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @git",
            "@voicemux-menu-git": #"label=git items="@status - @diff""#,
            "@voicemux-alias-status": #"label=status send="git status{Enter}""#,
            "@voicemux-alias-diff": #"label=diff send="git diff{Enter}""#,
        ])

        let git = key(1)
        XCTAssertTrue(git.waitToExist(timeout: 10))
        let labelled = expectation(for: NSPredicate(format: "label == %@", "git"), evaluatedWith: git)
        XCTAssertEqual(XCTWaiter().wait(for: [labelled], timeout: 10), .completed, "the toolbar has no git menu")

        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitToExist(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        if !keyboard.exists { keyboardToggle.tap() }
        XCTAssertTrue(keyboard.waitToExist(timeout: 8), "the software keyboard didn't come up")
        continuePastKeyboardTutorial()

        git.tap()
        let diff = app.buttons["diff"]
        XCTAssertTrue(diff.waitToExist(timeout: 5), "the menu didn't open")
        XCTAssertTrue(keyboard.exists, "opening the menu put the keyboard away")
        let keyboardTop = keyboard.frame.minY
        for entry in [app.buttons["status"], diff] {
            XCTAssertTrue(entry.exists, "\(entry.label) isn't in the menu")
            XCTAssertTrue(entry.isHittable, "\(entry.label) can't be tapped")
            XCTAssertLessThanOrEqual(
                entry.frame.maxY, keyboardTop,
                "\(entry.label) (\(entry.frame)) draws under the keyboard (top \(keyboardTop))"
            )
        }
        saveScreenshot(named: "toolbar-menu-over-keyboard")

        diff.tap()
        waitForReceivedInput(#"git diff\r"#)
    }
}
