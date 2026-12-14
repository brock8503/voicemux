import XCTest

/// A short tap in the terminal shows its edit menu while the keyboard is up: Paste and Select with text on the
/// clipboard, Select alone without. With the keyboard down a tap only brings it up, and a tap while the menu shows
/// only takes it away.
final class TerminalTapMenuUITests: VoiceMuxUITestCase {
    /// What the simulated tmux server has been sent for its panes, control characters escaped (`\e`).
    private var receivedInput: XCUIElement {
        app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
    }

    private var terminal: XCUIElement {
        app.otherElements["terminal.screen"].firstMatch
    }

    private var keyboard: XCUIElement {
        app.keyboards.firstMatch
    }

    /// The app puts `clipboard` on the clipboard itself (`GhosttyTerminalTapMenu`), nil emptying it: the runner's own
    /// writes, from the background, don't reach it. So the paste reads text the app wrote, which never asks leave.
    private func launchTerminal(clipboard: String?) {
        app.launchEnvironment["VOICEMUX_UI_TEST_CLIPBOARD"] = clipboard ?? ""
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        // Numbered lines down the pane, so a tap lands on a word to select.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "60"
        launchSeededSimulatorTerminal()
        XCTAssertTrue(terminal.waitToExist(timeout: 10), "no terminal")
    }

    /// A short tap a third of the way down the terminal, clear of the toolbar and the keyboard, on a numbered line's
    /// first word, so Select has a word under it.
    private func tapTerminal() {
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)).tap()
    }

    /// Brings the keyboard up with a tap, if it isn't up already.
    private func raiseKeyboard() {
        if !keyboard.exists { tapTerminal() }
        XCTAssertTrue(keyboard.waitToExist(timeout: 5), "the tap didn't bring the keyboard up")
        // The tap that raised it shows no menu.
        XCTAssertFalse(app.menuItems["Select"].waitToExist(timeout: 1), "a tap raising the keyboard showed the menu")
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testATapWithTheKeyboardUpShowsPasteAndPastesIntoThePane() {
        launchTerminal(clipboard: "echo tap-menu-paste")
        raiseKeyboard()

        tapTerminal()
        let paste = app.menuItems["Paste"]
        XCTAssertTrue(paste.waitToExist(timeout: 3), "no Paste with text on the clipboard")
        XCTAssertTrue(app.menuItems["Select"].exists, "no Select beside Paste")
        attachScreenshot("tap-menu-paste-select")

        paste.tap()
        XCTAssertTrue(receivedInput.waitToExist(timeout: 5), "no received-input probe")
        let pasted = expectation(
            for: NSPredicate(format: "value CONTAINS %@", "echo tap-menu-paste"), evaluatedWith: receivedInput
        )
        XCTAssertEqual(
            XCTWaiter().wait(for: [pasted], timeout: 5), .completed,
            "tmux received \(String(describing: receivedInput.value))"
        )
        XCTAssertTrue(keyboard.exists, "pasting put the keyboard down")
        XCTAssertFalse(app.alerts.firstMatch.exists, "pasting asked leave to read the clipboard")
    }

    @MainActor
    func testATapWithTheKeyboardDownOnlyBringsItUp() {
        launchTerminal(clipboard: "echo tap-menu-paste")
        if keyboard.exists {
            app.buttons["terminal.keyboard"].tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "the keyboard didn't go down")
        }
        raiseKeyboard()
        XCTAssertFalse(app.menuItems["Paste"].exists, "a tap raising the keyboard showed Paste")
    }

    @MainActor
    func testAnEmptyClipboardOffersOnlySelectWhichSelectsTheWord() {
        launchTerminal(clipboard: nil)
        raiseKeyboard()

        tapTerminal()
        let select = app.menuItems["Select"]
        XCTAssertTrue(select.waitToExist(timeout: 3), "no Select with an empty clipboard")
        XCTAssertFalse(app.menuItems["Paste"].exists, "Paste with nothing to paste")
        attachScreenshot("tap-menu-select-only")

        select.tap()
        XCTAssertTrue(app.menuItems["Copy"].waitToExist(timeout: 3), "Select didn't select a word with its Copy menu")
        attachScreenshot("tap-menu-selected-word")
    }

    @MainActor
    func testATapWhileTheMenuShowsOnlyTakesItAway() {
        launchTerminal(clipboard: "echo tap-menu-paste")
        raiseKeyboard()
        tapTerminal()
        XCTAssertTrue(app.menuItems["Paste"].waitToExist(timeout: 3), "no menu")

        tapTerminal()
        XCTAssertTrue(app.menuItems["Paste"].waitForNonExistence(timeout: 3), "the tap left the menu up")
        XCTAssertFalse(app.menuItems["Paste"].waitToExist(timeout: 1), "the dismissing tap showed it again")
        XCTAssertTrue(keyboard.exists, "the tap put the keyboard down")
    }

    @MainActor
    func testTheMenuPassesTheAccessibilityAudit() throws {
        launchTerminal(clipboard: "echo tap-menu-paste")
        raiseKeyboard()
        tapTerminal()
        XCTAssertTrue(app.menuItems["Paste"].waitToExist(timeout: 3), "no menu")

        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .contrast]) { issue in
            guard let element = issue.element, element.elementType == .menuItem else { return true }
            issues.append("\(element.label): \(issue.compactDescription)")
            return true
        }
        XCTAssertEqual(issues, [], "the audit flags the tap menu: \(issues)")
    }
}
