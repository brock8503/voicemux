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
        XCTAssertTrue(button.waitForExistence(timeout: 5), file: file, line: line)
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2), "no Settings on the servers", file: file, line: line)
        settings.tap()
        XCTAssertTrue(element("settings.theme").waitForExistence(timeout: 5), "Settings didn't open", file: file, line: line)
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
        XCTAssertTrue(source.waitForExistence(timeout: 5), "no source for \(key)", file: file, line: line)
        let matches = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: source)
        if XCTWaiter().wait(for: [matches], timeout: 5) != .completed {
            XCTFail("\(key) source is \(String(describing: source.value)), not \(value)", file: file, line: line)
        }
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

        XCTAssertTrue(element("settings.tmux.header").waitForExistence(timeout: 5), "no tmux config header")
        XCTAssertEqual(element("settings.tmux.header").label, "Config from: UI Test Server (tmux)")
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].isSelected, "the theme shown is the one tmux sets")
        XCTAssertFalse(app.buttons["settings.useTmux.theme"].exists, "nothing to go back to")
        saveScreenshot(named: "settings-theme-from-tmux")

        app.buttons["Dracula"].tap()
        waitForSource("theme", "This iPhone, tmux: Catppuccin Latte")
        let useTmux = app.buttons["settings.useTmux.theme"]
        XCTAssertTrue(useTmux.waitForExistence(timeout: 3))
        XCTAssertEqual(useTmux.label, "Use tmux value")
        saveScreenshot(named: "settings-theme-overridden")

        useTmux.tap()
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].waitForSelection(true, timeout: 3), "the tmux theme is back on screen")
        XCTAssertTrue(useTmux.waitForNonExistence(timeout: 3))

        // A setting tmux doesn't set keeps the default.
        let predictsTyping = element("settings.source.predictsTyping")
        for _ in 0..<4 where !predictsTyping.exists { settingsForm.swipeUp() }
        waitForSource("predictsTyping", "Default")
    }

    func testProblemsListTheRefusedOptions() {
        launchWithTmuxOptions(["@voicemux-theme": "neon", "@voicemux-font": "Not Installed Mono"])
        openSettingsFromTerminal()

        // The font tmux names isn't on this iPhone, so the default font is the one in use.
        waitForSource("font", "Default, tmux: Not Installed Mono isn't on this iPhone")
        let problems = element("settings.tmuxProblems")
        XCTAssertTrue(problems.waitForExistence(timeout: 3))
        XCTAssertTrue(problems.label.contains("2"), problems.label)
        problems.tap()
        XCTAssertTrue(element("tmuxProblems.list").waitForExistence(timeout: 3))
        let rows = app.descendants(matching: .any).matching(identifier: "tmuxProblems.problem")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3))
        let labels = rows.allElementsBoundByIndex.map { $0.label }
        XCTAssertEqual(labels.count, 2, "\(labels)")
        XCTAssertTrue(labels.contains { $0.contains("@voicemux-theme") && $0.contains("invalid-enum") }, "\(labels)")
        XCTAssertTrue(labels.contains { $0.contains("@voicemux-font") && $0.contains("Not Installed Mono") }, "\(labels)")
    }

    func testNewerSchemaAsksForAnUpdate() {
        launchWithTmuxOptions(["@voicemux-schema": "99"])
        openSettingsFromTerminal()

        let message = "Your tmux config uses a newer VoiceMux config format. Update the app."
        XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 5), "no update message in Settings")
        element("settings.tmuxProblems").tap()
        XCTAssertTrue(element("tmuxProblems.list").waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts[message].exists, "no update message with the problems")
    }

    /// Turning the server's switch off falls back to this iPhone's settings at once; turning it on reads the
    /// server's config again at once.
    func testServerSwitchTurnsTheTmuxConfigOffAndOn() {
        launchWithTmuxOptions(["@voicemux-theme": "latte"])

        setServerUsesTmuxConfig(false)
        openSettingsFromTerminal()
        XCTAssertFalse(element("settings.tmux.header").exists, "no tmux config is in use")
        XCTAssertTrue(app.buttons["Dracula"].isSelected)
        closeSettings()

        setServerUsesTmuxConfig(true)
        openSettingsFromTerminal()
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].waitForSelection(true, timeout: 3))
    }

    /// Edits the seeded server from Home, sets its tmux config switch, saves and goes back to its session.
    private func setServerUsesTmuxConfig(_ isOn: Bool, file: StaticString = #filePath, line: UInt = #line) {
        goHomeThroughMenu(file: file, line: line)
        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0..<3 where !server.isHittable { app.swipeUp() }
        server.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5)).tap()
        let edit = app.buttons["library.server.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), file: file, line: line)
        edit.tap()

        let toggle = app.switches["server.usesTmuxConfig"]
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 3), "no tmux config switch", file: file, line: line)
        XCTAssertEqual(toggle.label, "Use this server's tmux config", file: file, line: line)
        if (toggle.value as? String == "1") != isOn {
            toggle.switches.firstMatch.tap()
        }
        XCTAssertEqual(toggle.value as? String, isOn ? "1" : "0", file: file, line: line)
        app.buttons["connection.save"].tap()
        XCTAssertTrue(toggle.waitForNonExistence(timeout: 10), "the server didn't save", file: file, line: line)

        let back = app.navigationBars.buttons.firstMatch
        if back.waitForExistence(timeout: 2), !element("library.active-session.show").isHittable { back.tap() }
        let session = element("library.active-session.show")
        XCTAssertTrue(session.waitForExistence(timeout: 5), file: file, line: line)
        session.tap()
        XCTAssertTrue(app.buttons["terminal.navigation"].waitForExistence(timeout: 5), file: file, line: line)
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
