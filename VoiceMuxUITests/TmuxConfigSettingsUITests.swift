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
        _ = source.waitForExistence(timeout: 2)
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
        XCTAssertTrue(row.waitForExistence(timeout: 5), "no row holds the \(key) source", file: file, line: line)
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

        XCTAssertTrue(element("settings.tmux.header").waitForExistence(timeout: 5), "no tmux config header")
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
        XCTAssertTrue(useTmux.waitForExistence(timeout: 3))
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

    /// Settings opened from Home shows the config of the server whose session was last on screen. One server
    /// with options has no picker; the picker between servers is covered by the root model's unit tests.
    func testSettingsFromHomeShowsTheLastShownServersConfig() {
        launchWithTmuxOptions(["@voicemux-theme": "latte"])
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitForExistence(timeout: 10), "the session didn't open")
        goHomeThroughMenu()

        let settings = app.buttons["library.settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "no Settings on Home")
        settings.tap()
        let header = element("settings.tmux.header")
        XCTAssertTrue(header.waitForExistence(timeout: 5), "no tmux config header from Home")
        XCTAssertEqual(header.label, "Config from: UI Test Server (tmux)")
        XCTAssertFalse(element("settings.tmux.server").exists, "a picker with one server")
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].isSelected, "the theme shown is the server's")
        saveScreenshot(named: "settings-from-home-last-shown-server")
    }

    /// A server that sets nothing for VoiceMux leaves Settings as it was: no tmux header, no problems row and
    /// no source lines.
    func testServerWithoutOptionsShowsNoTmuxRows() {
        launchWithTmuxOptions(["@voicemux-schema": "1"])
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitForExistence(timeout: 10), "the session didn't open")
        openSettingsFromTerminal()

        XCTAssertFalse(element("settings.tmux.header").waitForExistence(timeout: 3), "a tmux header with no options")
        XCTAssertFalse(element("settings.tmuxProblems").exists, "a problems row with no options")
        XCTAssertFalse(element("settings.source.theme").exists, "a source line with no options")
        XCTAssertFalse(element("settings.source.font").exists, "a source line with no options")
        scrollSettings { false }
        XCTAssertFalse(element("settings.source.predictsTyping").exists, "a source line with no options")
    }

    /// A tmux font this iPhone doesn't have isn't offered back once overridden; the row says why.
    func testMissingTmuxFontIsNotOfferedBack() {
        launchWithTmuxOptions(["@voicemux-font": "Not Installed Mono", "@voicemux-theme": "latte"])
        openSettingsFromTerminal()
        waitForSource("font", "Default, tmux: Not Installed Mono isn't on this iPhone")

        let typeface = app.buttons["settings.typeface"]
        XCTAssertTrue(revealInSettings(typeface), "Typeface isn't reachable")
        typeface.tap()
        let defaultFont = app.buttons["JetBrains Mono (default)"]
        XCTAssertTrue(defaultFont.waitForExistence(timeout: 3), "no default typeface in the menu")
        defaultFont.tap()
        waitForSource("font", "This iPhone, tmux: Not Installed Mono isn't on this iPhone")
        XCTAssertFalse(app.buttons["settings.useTmux.font"].exists, "the missing tmux font is offered back")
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
        _ = app.staticTexts[message].waitForExistence(timeout: 5)
        XCTAssertTrue(revealInSettings(app.staticTexts[message]), "no update message in Settings")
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
        XCTAssertTrue(revealInSettings(element("settings.theme")), "no theme row")
        XCTAssertTrue(app.buttons["Dracula"].isSelected)
        closeSettings()

        setServerUsesTmuxConfig(true)
        openSettingsFromTerminal()
        waitForSource("theme", "tmux")
        XCTAssertTrue(app.buttons["Latte"].waitForSelection(true, timeout: 3))
    }

    /// A key added on this iPhone under `default` follows the server's own toolbar, on the terminal too.
    func testDeviceAdditionAppendsAfterTmuxItems() {
        launchWithTmuxOptions(["@voicemux-toolbar-default": "esc"])
        let toolbarKey = { (index: Int) in self.app.buttons["terminal.toolbar-key.\(index)"] }
        XCTAssertTrue(toolbarKey(0).waitForExistence(timeout: 10))
        XCTAssertTrue(toolbarKey(1).waitForNonExistence(timeout: 10), "tmux's toolbar has one key")
        openSettingsFromTerminal()

        let row = app.buttons["settings.toolbar-keys"]
        scrollSettings { isTappableInSettings(row) }
        row.tap()
        XCTAssertTrue(app.navigationBars["Toolbar & Composer"].waitForExistence(timeout: 3))
        XCTAssertFalse(element("settings.toolbar-keys.slot.0").exists, "tmux sets the toolbar, so no device base set")
        let profile = app.buttons["settings.inputs.profile.default"]
        XCTAssertTrue(profile.waitForExistence(timeout: 3), "no default profile")
        XCTAssertTrue(app.buttons["settings.inputs.profile.all"].exists, "no All apps entry")
        saveScreenshot(named: "settings-toolbar-and-composer")
        profile.tap()

        let tmuxItem = element("settings.inputs.toolbar.default.tmux.0")
        XCTAssertTrue(tmuxItem.waitForExistence(timeout: 3), "no tmux item under default")
        XCTAssertTrue(tmuxItem.label.contains("Escape"), tmuxItem.label)
        XCTAssertTrue(tmuxItem.label.contains("tmux"), tmuxItem.label)

        let add = app.buttons["settings.inputs.toolbar.default.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.tap()
        let tab = app.buttons["settings.inputs.add.key.tab"]
        XCTAssertTrue(tab.waitForExistence(timeout: 3))
        tab.tap()
        let added = element("settings.inputs.toolbar.default.added.0")
        XCTAssertTrue(added.waitForExistence(timeout: 3), "the added key isn't listed")
        XCTAssertTrue(added.label.contains("Tab"), added.label)
        saveScreenshot(named: "settings-toolbar-default-profile")

        app.navigationBars["default"].buttons.firstMatch.tap()
        let back = app.navigationBars["Toolbar & Composer"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        closeSettings()
        let tabKey = toolbarKey(1)
        XCTAssertTrue(tabKey.waitForExistence(timeout: 5), "the toolbar has no added key")
        XCTAssertEqual([toolbarKey(0).label, tabKey.label], ["Escape", "Tab"])
        XCTAssertFalse(toolbarKey(2).exists, "the toolbar is tmux's key, then this iPhone's")
    }

    /// An alias on the server's toolbar opens from Settings to show exactly what it sends, key tokens and all.
    func testAliasDetailShowsTheExactSendText() {
        launchWithTmuxOptions([
            "@voicemux-toolbar-default": "esc @c",
            "@voicemux-alias-c": #"label=hi hint="Says hi" send="hi{Enter}""#,
        ])
        XCTAssertTrue(app.buttons["terminal.toolbar-key.1"].waitForExistence(timeout: 10))
        openSettingsFromTerminal()

        let row = app.buttons["settings.toolbar-keys"]
        scrollSettings { isTappableInSettings(row) }
        row.tap()
        let profile = app.buttons["settings.inputs.profile.default"]
        XCTAssertTrue(profile.waitForExistence(timeout: 3))
        profile.tap()
        let alias = element("settings.inputs.toolbar.default.tmux.1")
        XCTAssertTrue(alias.waitForExistence(timeout: 3), "no alias row")
        alias.tap()

        let text = element("tmuxAlias.text")
        XCTAssertTrue(text.waitForExistence(timeout: 3), "the alias detail didn't open")
        XCTAssertEqual(text.label, "hi{Enter}")
        XCTAssertTrue(element("tmuxAlias.action").label.contains("Sends keys"), element("tmuxAlias.action").label)
        XCTAssertTrue(element("tmuxAlias.hint").label.contains("Says hi"), element("tmuxAlias.hint").label)
        saveScreenshot(named: "settings-alias-detail")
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
