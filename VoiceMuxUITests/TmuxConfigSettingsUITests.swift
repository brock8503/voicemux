import XCTest

/// Settings over a session say where each setting comes from: the server's tmux config, this iPhone or the
/// default. A tmux value can be overridden here, and the override dropped again.
final class TmuxConfigSettingsUITests: VoiceMuxUITestCase {
    private func launchWithTmuxOptions(_ options: [String: String]) {
        let data = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys])
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = data.map { String(decoding: $0, as: UTF8.self) }
        launchSeededSimulatorTerminal()
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Settings over the terminal, from the navigation menu's Servers level.
    private func openSettingsFromTerminal(file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitToExist(timeout: 5), file: file, line: line)
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 2), "no Settings on the servers", file: file, line: line)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings didn't open", file: file, line: line)
    }

    private func closeSettings() {
        app.buttons["terminal.settings.done"].tap()
        XCTAssertTrue(element("settings.theme").waitForNonExistence(timeout: 3))
    }

    /// Waits until the source row for `key` reads `value` to VoiceOver.
    private func waitForSource(
        _ key: String,
        _ value: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let source = element("settings.source.\(key)")
        _ = source.waitToExist(timeout: 2)
        XCTAssertTrue(revealInSettings(source), "no source for \(key)", file: file, line: line)
        let matches = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: source)
        if XCTWaiter().wait(for: [matches], timeout: 5) != .completed {
            XCTFail("\(key) source is \(String(describing: source.value)), not \(value)", file: file, line: line)
        }
    }

    /// Asserts that `key`'s source line sits in the same Form row as its control, not in a row of its own.
    private func assertSourceInRow(
        _ key: String,
        control: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        revealInSettings(element("settings.source.\(key)"))
        let row = app.cells.containing(.any, identifier: "settings.source.\(key)").firstMatch
        XCTAssertTrue(row.waitToExist(timeout: 5), "no row holds the \(key) source", file: file, line: line)
        XCTAssertTrue(
            row.descendants(matching: .any)[control].exists,
            "the \(key) source isn't in the row of \(control)",
            file: file,
            line: line
        )
    }

    private func saveScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTmuxThemeShowsSourceAndCanBeOverridden() {
        launchWithTmuxOptions(["@voicemux-theme": "latte"])
        openSettingsFromTerminal()

        XCTAssertTrue(element("settings.tmux.header").waitToExist(timeout: 5), "no tmux config header")
        XCTAssertEqual(element("settings.tmux.header").label, "Config from: UI Test Server (tmux)")
        waitForSource("theme", "tmux")
        assertSourceInRow("theme", control: "settings.theme")
        assertSourceInRow("font", control: "settings.typeface")
        // The font row is above the theme's; back to the theme, which can be below the fold again.
        XCTAssertTrue(revealInSettings(element("settings.theme")), "no theme row")
        XCTAssertTrue(app.buttons["Latte"].isSelected, "the theme shown is the one tmux sets")
        XCTAssertFalse(app.buttons["settings.useTmux.theme"].exists, "nothing to go back to")
        saveScreenshot(named: "settings-theme-from-tmux")

        app.buttons["Dracula"].tap()
        waitForSource("theme", "This iPhone, tmux: Catppuccin Latte")
        let useTmux = app.buttons["settings.useTmux.theme"]
        XCTAssertTrue(useTmux.waitToExist(timeout: 3))
        XCTAssertEqual(useTmux.label, "Use tmux value")
        saveScreenshot(named: "settings-theme-overridden")

        useTmux.tap()
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].waitForSelection(true, timeout: 3), "the tmux theme is back on screen")
        XCTAssertTrue(useTmux.waitForNonExistence(timeout: 3))

        // A setting tmux doesn't set keeps the default.
        let predictsTyping = element("settings.source.predictsTyping")
        scrollSettings { predictsTyping.exists }
        waitForSource("predictsTyping", "Default")
    }

    func testNewerSchemaAsksForAnUpdate() {
        launchWithTmuxOptions(["@voicemux-schema": "99"])
        openSettingsFromTerminal()

        let message = "Your tmux config uses a newer VoiceMux config format. Update the app."
        _ = app.staticTexts[message].waitToExist(timeout: 5)
        XCTAssertTrue(revealInSettings(app.staticTexts[message]), "no update message in Settings")
        element("settings.tmuxProblems").tap()
        XCTAssertTrue(element("tmuxProblems.list").waitToExist(timeout: 3))
        XCTAssertTrue(app.staticTexts[message].exists, "no update message with the problems")
    }
}

private extension XCUIElement {
    func waitForSelection(_ selected: Bool, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isSelected == %@", NSNumber(value: selected))
        return XCTWaiter().wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: self)],
            timeout: timeout
        ) == .completed
    }
}
