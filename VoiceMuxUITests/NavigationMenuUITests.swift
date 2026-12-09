import XCTest

/// The terminal's one navigation menu: its title and button, its levels, and each row's two targets.
final class NavigationMenuUITests: VoiceMuxUITestCase {
    /// Settings opened from a terminal has the agent's section, as Settings opened from Home does.
    func testSettingsFromATerminalHasTheAgentSection() {
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5), "Settings didn't open")

        let agentID = app.textFields["agent.settings.agent-id"]
        scrollSettings { agentID.exists }
        XCTAssertTrue(agentID.exists, "Settings from a terminal has no Agent section")
    }

    /// A session another client makes after the attach shows among the server's sessions while the menu is on them:
    /// tmux says the sessions changed, and the app lists them again.
    func testASessionMadeElsewhereShowsInTheOpenSessionsLevel() {
        let late = "made-elsewhere"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION"] = late
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER"] = "12"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        back.tap()
        let newSession = app.buttons["terminal.navigation.new-session"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 3), "not on the sessions")
        let row = app.buttons["terminal.navigation.session.\(late)"]
        XCTAssertFalse(row.exists, "listed before it was made")
        attach(app.screenshot(), name: "sessions-before")

        XCTAssertTrue(row.waitForExistence(timeout: 20), "the session made elsewhere didn't show")
        XCTAssertTrue(newSession.exists, "the menu left the sessions")
        attach(app.screenshot(), name: "sessions-after")
    }

    func testTheTitleAndTheButtonOpenTheMenuOnItsWindows() {
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        let width = app.windows.firstMatch.frame.width
        XCTAssertLessThan(title.frame.minX, width / 4, "the title isn't on the leading edge: \(title.frame)")
        XCTAssertGreaterThan(button.frame.midX, width * 3 / 4, "the button isn't under a right thumb: \(button.frame)")
        XCTAssertFalse(app.buttons["terminal.home"].exists, "Home is in the menu now")

        button.tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        attach(app.screenshot(), name: "menu-windows")
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].exists)
        let window = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'")).firstMatch
        XCTAssertTrue(window.exists, "no window rows")

        // The title opens the window's panes; back returns to the windows.
        window.tap()
        // Both ways to split show at once, as the last row.
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["terminal.navigation.split-down"].exists)
        XCTAssertFalse(app.buttons["terminal.navigation.split"].exists, "split no longer takes a tap to show its directions")
        attach(app.screenshot(), name: "menu-panes")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 2))

        // Back from the windows goes up to the server's sessions, the current one connected.
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 2))
        attach(app.screenshot(), name: "menu-sessions")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.home"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["terminal.navigation.back"].exists)
        attach(app.screenshot(), name: "menu-servers")

        // A tap outside closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))

        // The window half of the title opens the windows.
        title.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 2))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))

        // The session half opens the server's sessions.
        let session = app.buttons["terminal.navigation.title.session"]
        XCTAssertTrue(session.exists)
        XCTAssertLessThan(session.frame.maxX, title.frame.minX + 1, "the session half isn't before the window half")
        session.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["terminal.navigation.new-window"].exists)
        attach(app.screenshot(), name: "title-session-opens-sessions")
    }

    /// Home is on every level, at the top right of the menu across from the back chevron, and goes Home.
    func testHomeIsAtTheTopRightOfEveryLevel() {
        launchSeededSimulatorTerminal()
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        let home = app.buttons["terminal.navigation.home"]

        func assertHomeAtTopRight(_ level: String, line: UInt = #line) {
            XCTAssertTrue(home.waitForExistence(timeout: 2), "no Home on the \(level)", line: line)
            let menuFrame = menu.frame
            let homeFrame = home.frame
            XCTAssertGreaterThan(homeFrame.midX, menuFrame.maxX - 56, "Home isn't at the right on the \(level): \(homeFrame) in \(menuFrame)", line: line)
            XCTAssertLessThan(homeFrame.midY, menuFrame.minY + 52, "Home isn't at the top on the \(level): \(homeFrame) in \(menuFrame)", line: line)
        }

        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 2))
        assertHomeAtTopRight("windows")
        let window = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'")).firstMatch
        window.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 2))
        assertHomeAtTopRight("panes")
        attach(app.screenshot(), name: "home-on-panes")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 2))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 2))
        assertHomeAtTopRight("sessions")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.back"].waitForNonExistence(timeout: 2), "not on the servers")
        assertHomeAtTopRight("servers")
        attach(app.screenshot(), name: "home-on-servers")

        home.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["library.active-session.show"].firstMatch.waitForExistence(timeout: 5), "Home didn’t go Home")
    }

    /// Under Home, which covers the terminal, VoiceOver reaches none of the terminal's controls: its title sat over
    /// Home's Settings button, and its toolbar keys and composer under Home's rows. Back in the terminal they are
    /// all there again, its session still connected.
    func testHomeHidesTheTerminalsControlsFromVoiceOver() {
        launchSeededSimulatorTerminal()
        let terminalControls = [
            "terminal.navigation.title.session", "terminal.navigation", "terminal.toolbar-key.0",
            "terminal.composer.toggle", "terminal.keyboard",
        ]
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let home = app.buttons["terminal.navigation.home"]
        XCTAssertTrue(home.waitForExistence(timeout: 3))
        home.tap()
        let session = app.buttons["library.active-session.show"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 5), "Home didn't open")
        for id in terminalControls {
            XCTAssertTrue(
                app.descendants(matching: .any)[id].firstMatch.waitForNonExistence(timeout: 2),
                "\(id) is reachable under Home"
            )
        }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Ask VoiceMux'")).count, 1)
        XCTAssertTrue(
            app.textViews["terminal.input"].waitForNonExistence(timeout: 2), "the terminal's input is reachable under Home"
        )

        session.tap()
        for id in terminalControls {
            XCTAssertTrue(app.buttons[id].waitForExistence(timeout: 5), "\(id) didn't come back with the terminal")
        }
        XCTAssertTrue(app.staticTexts["terminal.status.ready"].waitForExistence(timeout: 5), "the session isn't ready")
        XCTAssertTrue(app.textViews["terminal.input"].waitForExistence(timeout: 5), "the terminal's input didn't come back")
        app.buttons["terminal.keyboard"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard doesn't open on the terminal")
    }

    /// The Servers level has Settings at its top left, where the other levels have back, and a + as its last row
    /// that adds a server.
    /// Export Logs from Settings over a terminal whose composer holds a draft: the share sheet stays up, over Settings,
    /// long enough to save or AirDrop the file, and the composer doesn't take the keyboard back meanwhile.
    func testExportLogsFromSettingsOverTheTerminalKeepsTheShareSheetUp() {
        launchSeededSimulatorTerminal()
        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("a draft")

        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        app.buttons["terminal.navigation"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let theme = app.descendants(matching: .any)["settings.theme"].firstMatch
        XCTAssertTrue(theme.waitForExistence(timeout: 5), "Settings didn't open")

        let export = app.buttons["settings.export-logs"]
        scrollSettings { isTappableInSettings(export) }
        XCTAssertTrue(export.isHittable, "Export Logs isn't on screen")
        export.tap()

        let shareSheet = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'ActivityListView' OR identifier == 'UIActivityContentView'")
        ).firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 8), "no share sheet")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        attach(app.screenshot(), name: "export-logs-after-3s")
        XCTAssertTrue(shareSheet.exists, "the share sheet went away")
        XCTAssertTrue(export.exists, "Settings went away under the share sheet")
        XCTAssertFalse(
            (field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false,
            "the composer took the keyboard back while a sheet was up"
        )
    }

    func testTheServersLevelOpensSettingsAndAddsAServer() {
        launchSeededSimulatorTerminal()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        func openServers() {
            let button = app.buttons["terminal.navigation"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(menu.waitForExistence(timeout: 3))
            let back = app.buttons["terminal.navigation.back"]
            while back.waitForExistence(timeout: 1) { back.tap() }
        }

        openServers()
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2), "no Settings on the servers")
        XCTAssertLessThan(settings.frame.midX, menu.frame.minX + 56, "Settings isn't at the left: \(settings.frame) in \(menu.frame)")
        XCTAssertLessThan(settings.frame.midY, menu.frame.minY + 52, "Settings isn't at the top: \(settings.frame) in \(menu.frame)")
        let addServer = app.buttons["terminal.navigation.add-server"]
        XCTAssertTrue(addServer.exists, "no + on the servers")
        let server = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.server.'")).firstMatch
        XCTAssertGreaterThan(addServer.frame.minY, server.frame.minY, "the + isn't after the servers")
        attach(app.screenshot(), name: "servers-settings-add")

        settings.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].firstMatch.waitForExistence(timeout: 5), "Settings didn't open")
        attach(app.screenshot(), name: "settings-over-terminal")
        let done = app.buttons["terminal.settings.done"]
        XCTAssertTrue(done.exists)
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].firstMatch.waitForNonExistence(timeout: 3))

        openServers()
        app.buttons["terminal.navigation.add-server"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.textFields["connection.host"].waitForExistence(timeout: 5), "Add Server didn't open")
        attach(app.screenshot(), name: "add-server-over-terminal")
    }

    /// A tap that misses the back chevron by a little still goes back, and a tap anywhere else in the menu never
    /// closes it: only a tap outside the menu does.
    func testANearMissOnBackGoesBackAndNeverClosesTheMenu() {
        launchSeededSimulatorTerminal()
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        let back = app.buttons["terminal.navigation.back"]
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func openWindows() {
            if !menu.exists { button.tap() }
            XCTAssertTrue(menu.waitForExistence(timeout: 3))
            XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 2))
        }

        // The header's middle, on the level's name: nothing happens, and the menu stays.
        openWindows()
        let header = menu.frame
        origin.withOffset(CGVector(dx: header.midX, dy: header.minY + 14)).tap()
        XCTAssertFalse(menu.waitForNonExistence(timeout: 1), "a tap on the header closed the menu")
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].exists, "a tap on the header changed the level")

        // The chevron is drawn 18 points in from the menu's leading edge, about 26 down from its top, and the first
        // row starts 52 down. Beside the chevron, between it and the menu's edge:
        XCTAssertTrue(back.exists)
        origin.withOffset(CGVector(dx: menu.frame.minX + 6, dy: menu.frame.minY + 26)).tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 2), "a tap left of back didn't go back")
        XCTAssertTrue(menu.exists, "a tap left of back closed the menu")

        // Just below and right of the chevron.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))
        openWindows()
        origin.withOffset(CGVector(dx: menu.frame.minX + 54, dy: menu.frame.minY + 46)).tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 2), "a tap below right of back didn't go back")
        XCTAssertTrue(menu.exists, "a tap below right of back closed the menu")
    }

    /// With the keyboard up the toolbar rides above it; a long menu scrolls in the space above the toolbar
    /// instead of running under it.
    func testTheMenuStaysAboveTheToolbarWithTheKeyboardUp() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]},{"id":1,"index":1,"name":"window-1","panes":[1]},{"id":2,"index":2,"name":"window-2","panes":[2]},{"id":3,"index":3,"name":"window-3","panes":[3]},{"id":4,"index":4,"name":"window-4","panes":[4]},{"id":5,"index":5,"name":"window-5","panes":[5]},{"id":6,"index":6,"name":"window-6","panes":[6]},{"id":7,"index":7,"name":"window-7","panes":[7]},{"id":8,"index":8,"name":"window-8","panes":[8]},{"id":9,"index":9,"name":"window-9","panes":[9]}]"#
        launchSeededSimulatorTerminal()
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()

        app.buttons["terminal.navigation"].tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let key = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(key.exists)
        attach(app.screenshot(), name: "menu-with-keyboard")
        XCTAssertLessThanOrEqual(menu.frame.maxY, key.frame.minY, "menu \(menu.frame) overlaps the toolbar \(key.frame)")
    }

    /// A tap below the open menu, on the agent's bar or the toolbar under it, closes the menu and does nothing
    /// else: the bar's empty space, a toolbar key, the composer button, and the agent's compose and orb buttons.
    func testATapOnTheBottomChromeClosesTheMenuAndDoesNothingElse() {
        launchSeededSimulatorTerminal()
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()

        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        let agentBar = app.descendants(matching: .any)["agent.dock.placeholder"].firstMatch
        let ctrl = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(agentBar.waitForExistence(timeout: 5))
        func openPanes() {
            app.buttons["terminal.navigation.title.pane"].tap()
            XCTAssertTrue(menu.waitForExistence(timeout: 3), "the panes menu didn't open")
        }
        func assertOnlyClosed(_ what: String, line: UInt = #line) {
            XCTAssertTrue(menu.waitForNonExistence(timeout: 2), "a tap on \(what) left the menu open", line: line)
            XCTAssertFalse(app.otherElements["terminal.composer.bounds"].exists, "a tap on \(what) opened the composer", line: line)
            XCTAssertFalse(app.descendants(matching: .any)["agent.drawer"].exists, "a tap on \(what) opened the agent", line: line)
            XCTAssertFalse(app.descendants(matching: .any)["agent.voice"].exists, "a tap on \(what) started voice", line: line)
            XCTAssertNotEqual(ctrl.value as? String, "Armed", "a tap on \(what) pressed a key", line: line)
        }

        // The bar's empty space, left of its buttons, at their height.
        openPanes()
        attach(app.screenshot(), name: "panes-menu-with-keyboard")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.width * 0.25, dy: agentBar.frame.midY))
            .tap()
        assertOnlyClosed("the agent bar's empty space")

        openPanes()
        ctrl.tap()
        assertOnlyClosed("a toolbar key")

        openPanes()
        app.buttons["terminal.composer.toggle"].tap()
        assertOnlyClosed("the composer button")

        openPanes()
        app.buttons["agent.dock"].tap()
        assertOnlyClosed("the agent's compose button")

        openPanes()
        app.buttons["agent.dock.voice"].tap()
        assertOnlyClosed("the agent's orb")
    }

    /// A window's leading icon goes to it at once; its title only opens its panes.
    func testAWindowsIconGoesThereAndItsTitleOpensItsPanes() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]},{"id":2,"index":4,"name":"a-very-long-window-name-that-runs-past-the-menu","panes":[5]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)

        app.buttons["terminal.navigation"].tap()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3))
        attach(app.screenshot(), name: "menu-long-name")
        let long = app.buttons["terminal.navigation.window.a-very-long-window-name-that-runs-past-the-menu"]
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertLessThanOrEqual(long.frame.maxX, menu.frame.maxX + 1, "the long name pushed past the menu: \(long.frame)")
        logs.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 2))
        XCTAssertTrue(title.label.hasSuffix("window-0"), "opening a window's panes went to it: \(title.label)")
        app.buttons["terminal.navigation.back"].tap()

        app.buttons["terminal.navigation.window.logs.connect"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 2))
        let moved = NSPredicate { _, _ in title.label.hasSuffix("logs") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5), .completed,
                       title.label)
    }

    /// A window's row shows a dot for each pane running an agent after its pane count, most urgent first, four at
    /// most, and reads them out; a window with no agent has none. In Dracula and in Latte.
    /// Rows carry tmux's own numbers: windows their window index, panes their pane index, in one column.
    func testRowsShowTmuxsOwnIndexes() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":8,"name":"zsh","panes":[0,1]},{"id":1,"index":9,"name":"build","panes":[2]},{"id":2,"index":10,"name":"editor","panes":[3,4]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        for (name, label) in [("build", "9: build"), ("editor", "10: editor")] {
            let row = app.buttons["terminal.navigation.window.\(name)"]
            XCTAssertTrue(row.waitForExistence(timeout: 3))
            let read = NSPredicate(format: "label BEGINSWITH %@", label)
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: read, object: row)], timeout: 5), .completed,
                "read as \(row.label)"
            )
        }
        attach(app.screenshot(), name: "menu-indexes")
        app.buttons["terminal.navigation.window.editor"].tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 3), "no panes in the menu")
        for (position, prefix) in ["0: ", "1: "].enumerated() {
            let row = rows.element(boundBy: position)
            let read = NSPredicate(format: "label BEGINSWITH %@", prefix)
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: read, object: row)], timeout: 5), .completed,
                "read as \(row.label)"
            )
        }
    }

    func testWindowRowsShowTheirAgentsMostUrgentFirst() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":1,"name":"agents","panes":[2,3,4,5,6,7]},{"id":2,"index":2,"name":"claude","panes":[8]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_AGENT_STATES"] = #"{"2":"0","3":"1","4":"2","5":"1","6":"0","7":"0","8":"1"}"#
        for theme in ["dracula", "latte"] {
            app.terminate()
            if theme == "latte" {
                app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = #"{"@voicemux-theme":"latte"}"#
            }
            launchSeededSimulatorTerminal()
            app.buttons["terminal.navigation"].tap()
            let agents = app.buttons["terminal.navigation.window.agents"]
            XCTAssertTrue(agents.waitForExistence(timeout: 3))
            let read = NSPredicate(format: "label == %@", "1: agents, 6 panes, 1 agent needs attention, 2 working, 3 idle")
            XCTAssertEqual(
                XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: read, object: agents)], timeout: 5), .completed,
                "read as \(agents.label)"
            )
            XCTAssertEqual(app.buttons["terminal.navigation.window.claude"].label, "2: claude, 1 pane, 1 agent working")
            XCTAssertEqual(app.buttons["terminal.navigation.window.window-0"].label, "0: window-0", "a window with no agent")
            attach(app.screenshot(), name: "window-agent-dots-\(theme)")
        }
    }

    func testThePaneSegmentOpensTheWindowsPanes() {
        launchSeededSimulatorTerminal()
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 2))
    }

    /// Close Pane asks first: Cancel keeps the pane, Close Pane closes it on the simulated tmux server.
    func testClosePaneAsksBeforeClosingThePane() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
        let before = rows.count
        XCTAssertGreaterThan(before, 1, "the window needs two panes to close one")

        func askToClose() {
            rows.element(boundBy: 0).tap()
            let close = app.buttons["terminal.navigation.pane-action.close"]
            XCTAssertTrue(close.waitForExistence(timeout: 3), "no Close Pane action")
            close.tap()
        }

        askToClose()
        let alert = app.alerts["Close this pane?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Close Pane didn't ask")
        XCTAssertTrue(alert.staticTexts["Anything running in it stops."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertEqual(rows.count, before, "Cancel closed the pane")

        askToClose()
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Close Pane didn't ask the second time")
        alert.buttons["Close Pane"].tap()
        let closed = NSPredicate { _, _ in rows.count == before - 1 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: closed, object: nil)], timeout: 8), .completed,
                       "the pane stayed after confirming: \(rows.count) of \(before)")
    }

    /// Closing a background window's only pane closes the window, and the window leaves the menu's list.
    func testClosingABackgroundWindowsOnlyPaneTakesTheWindowFromTheList() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"shell","panes":[0]},{"id":1,"index":1,"name":"logs","panes":[1]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let shell = app.buttons["terminal.navigation.window.shell"]
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "no logs window in the menu")
        logs.tap()
        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "no pane in logs")
        row.tap()
        let close = app.buttons["terminal.navigation.pane-action.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 3), "no Close Pane action")
        close.tap()
        let alert = app.alerts["Close this pane?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Close Pane didn't ask")
        alert.buttons["Close Pane"].tap()

        // The menu may stay on the closed window's grid; its list is one level up.
        let back = app.buttons["terminal.navigation.back"]
        if !shell.waitForExistence(timeout: 3), back.exists { back.tap() }
        XCTAssertTrue(shell.waitForExistence(timeout: 3), "the menu didn't show the windows")
        XCTAssertTrue(logs.waitForNonExistence(timeout: 8), "the closed window stayed in the list")
    }

    /// Rename on a pane's grid titles the pane on the simulated tmux server: Save waits for a name tmux takes, and
    /// after it the menu stays on the pane's grid, whose header shows the new name.
    func testRenamePaneFromItsGrid() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
        rows.element(boundBy: 0).tap()
        let rename = app.buttons["terminal.navigation.pane-action.rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 3), "no pane grid")
        XCTAssertTrue(rename.isEnabled, "Rename is off for a tmux pane")
        rename.tap()

        let alert = app.alerts["Rename Pane"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Rename didn't ask for a name")
        // An alert's text field loses its identifier; it's the alert's only one. Save shows as a button in a button.
        let field = alert.textFields.firstMatch
        let save = alert.buttons["terminal.navigation.rename.save"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        XCTAssertEqual(field.value as? String, "zsh", "the field doesn't start from the pane's name")
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        XCTAssertFalse(save.isEnabled, "Save is on with no name")
        field.typeText("api logs")
        XCTAssertTrue(save.isEnabled, "Save is off with a name")
        save.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        let renamed = NSPredicate { _, _ in header.label.contains("api logs") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: renamed, object: nil)], timeout: 8), .completed,
                       "the header still reads \(header.label)")
        XCTAssertTrue(app.buttons["terminal.navigation.pane-action.close"].exists, "the menu left the pane's grid")
        XCTAssertTrue(waitForKeyboard(owner: nil, terminalFirstResponder: false), "the terminal took a keyboard it didn't have")
    }

    /// With the terminal's keyboard up, Rename's alert takes the keyboard for its field, so what's typed names the
    /// pane and never reaches the shell; Cancel and Save each give the keyboard back to the terminal.
    func testTheRenameAlertTakesTheKeyboardAndGivesItBack() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "the terminal's keyboard isn't up")

        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
        rows.element(boundBy: 0).tap()
        let rename = app.buttons["terminal.navigation.pane-action.rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 3), "no pane grid")
        let alert = app.alerts["Rename Pane"]

        func typeIntoTheAlert(_ text: String) {
            rename.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 3), "Rename didn't ask for a name")
            // The terminal stays the keyboard's owner to return to, but lets go of it while the alert is up.
            XCTAssertTrue(waitForKeyboard(owner: nil, terminalFirstResponder: false), "the terminal kept the keyboard under the alert")
            let field = alert.textFields.firstMatch
            field.typeText(text)
            XCTAssertEqual(field.value as? String, "zsh\(text)", "what was typed missed the field")
        }

        typeIntoTheAlert("-a")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "Cancel didn't give the keyboard back")

        typeIntoTheAlert("-b")
        alert.buttons["terminal.navigation.rename.save"].firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "Save didn't give the keyboard back")
    }

    /// Waits for the screen's keyboard probe to name `owner` (any, if nil) and whether the terminal is first responder.
    private func waitForKeyboard(owner: String?, terminalFirstResponder: Bool, timeout: TimeInterval = 5) -> Bool {
        let probe = app.otherElements["terminal.keyboard.continuity"]
        let responder = "firstResponder=\(terminalFirstResponder);"
        let matches = NSPredicate { _, _ in
            guard let value = probe.value as? String, value.contains(responder) else { return false }
            return owner.map { value.hasPrefix("owner=\($0);") } ?? true
        }
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: matches, object: nil)], timeout: timeout) == .completed
    }

    /// Move asks for W:P, tmux's window and pane numbers, and joins the pane to that window beside that pane. Move
    /// stays off until the field names another pane; after it, the menu shows the pane in its new window.
    func testMovePaneJoinsTheWindowAtWP() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 3), "window-0 needs two panes")
        rows.element(boundBy: 1).tap()
        let move = app.buttons["terminal.navigation.pane-action.move"]
        XCTAssertTrue(move.waitForExistence(timeout: 3), "no Move tile")
        XCTAssertTrue(move.isEnabled, "Move is off with another pane to join")
        move.tap()

        // An alert's text field drops its identifier, so it is found by the alert it is in.
        let alert = app.alerts["Move 1: zsh (2)"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Move didn't ask for W:P")
        XCTAssertTrue(alert.staticTexts["Enter the window and pane, as W:P. zsh (2) joins that window beside that pane."].exists)
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.exists, "no W:P field")
        // The alert nests the button in another of the same identifier.
        let confirm = alert.buttons["terminal.navigation.move.confirm"].firstMatch
        XCTAssertFalse(confirm.isEnabled, "Move is on with an empty field")
        field.typeText("0:1")
        XCTAssertFalse(confirm.isEnabled, "Move is on for the pane itself")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        field.typeText("3:0")
        XCTAssertTrue(confirm.isEnabled, "Move is off for logs' pane 0")
        attach(app.screenshot(), name: "move-alert")
        confirm.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        // The pane's grid, in its new window: back goes to logs' panes, now two.
        XCTAssertTrue(app.buttons["terminal.navigation.pane-action.move"].waitForExistence(timeout: 5), "no pane grid after Move")
        let back = app.buttons["terminal.navigation.back"]
        let inLogs = NSPredicate(format: "label == %@", "Back to logs")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: inLogs, object: back)], timeout: 5), .completed,
                       "the grid isn't in logs: \(back.label)")
        back.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 3), "back didn't land on panes")
        let two = NSPredicate { _, _ in rows.count == 2 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: two, object: nil)], timeout: 5), .completed,
                       "logs has \(rows.count) panes")
    }

    /// A window row swiped left shows Edit, which opens the window's grid under its "N: name"; its Layout opens tmux's
    /// five presets, and a preset closes the menu.
    func testSwipingAWindowShowsEditWhichOpensItsGrid() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4,5]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "no logs window in the menu")
        XCTAssertFalse(app.buttons["terminal.navigation.window.logs.edit"].exists, "Edit shows before a swipe")
        logs.swipeLeft()
        let edit = app.buttons["terminal.navigation.window.logs.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        attach(app.screenshot(), name: "window-edit")
        edit.tap()

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 3), "Edit didn't open a grid")
        XCTAssertEqual(header.label, "3: logs")
        for action in ["open", "rename", "split-right", "split-down", "layout", "move", "close"] {
            XCTAssertTrue(app.buttons["terminal.navigation.window-action.\(action)"].exists, "no \(action) tile")
        }
        attach(app.screenshot(), name: "window-grid")
        app.buttons["terminal.navigation.window-action.layout"].tap()

        let presets = ["even-horizontal", "even-vertical", "main-horizontal", "main-vertical", "tiled"]
        XCTAssertTrue(app.buttons["terminal.navigation.layout.even-horizontal"].waitForExistence(timeout: 3), "no layout grid")
        for preset in presets {
            XCTAssertTrue(app.buttons["terminal.navigation.layout.\(preset)"].exists, "no \(preset) tile")
        }
        XCTAssertEqual(header.label, "3: Layout")
        attach(app.screenshot(), name: "layout-grid")
        app.buttons["terminal.navigation.layout.even-horizontal"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 3),
                      "a layout didn't close the menu")
    }

    /// A swipe left on the session on screen shows Edit, which opens its grid; New Window there opens a window and
    /// closes the menu. Detach Others stays off with this the session's only client.
    func testSwipingASessionShowsEditAndItsGrid() {
        // A simulated server, which makes the window New Window asks for.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let titleBefore = title.label
        app.buttons["terminal.navigation"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitForExistence(timeout: 3))

        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.session.' AND NOT identifier ENDSWITH '.connect' AND NOT identifier ENDSWITH '.edit'"
        )).firstMatch
        XCTAssertTrue(row.exists, "no session rows")
        let identifier = row.identifier
        XCTAssertFalse(app.buttons["\(identifier).edit"].exists, "Edit shows before a swipe")
        row.swipeLeft()
        let edit = app.buttons["\(identifier).edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        attach(app.screenshot(), name: "session-edit")
        edit.tap()

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        XCTAssertTrue(header.waitForExistence(timeout: 3), "Edit didn't open a grid")
        XCTAssertEqual(header.label, String(identifier.dropFirst("terminal.navigation.session.".count)), "the header isn't the name")
        for action in ["open", "rename", "new-window", "detach-others", "close"] {
            XCTAssertTrue(app.buttons["terminal.navigation.session-action.\(action)"].exists, "no \(action) tile")
        }
        XCTAssertFalse(app.buttons["terminal.navigation.session-action.detach-others"].isEnabled, "no other client to detach")
        XCTAssertTrue(app.buttons["terminal.navigation.session-action.new-window"].isEnabled)
        attach(app.screenshot(), name: "session-grid")

        app.buttons["terminal.navigation.session-action.new-window"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 3),
                      "New Window didn't close the menu")
        let changed = NSPredicate(format: "label != %@", titleBefore)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: changed, evaluatedWith: title)], timeout: 5), .completed,
                       "the title's window didn't change: \(title.label)")
    }

    /// Opens the menu on the sessions and the session on screen's grid, from its row's Edit.
    private func openTheCurrentSessionsGrid() {
        app.buttons["terminal.navigation"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitForExistence(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.session.' AND NOT identifier ENDSWITH '.connect' AND NOT identifier ENDSWITH '.edit'"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), "no session rows")
        row.swipeLeft()
        let edit = app.buttons["\(row.identifier).edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        edit.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.session-action.rename"].waitForExistence(timeout: 3), "no session grid")
    }

    /// Rename on the session's grid renames it in tmux; the grid's header and the title's session take the new name.
    func testRenameSessionFromItsGrid() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        launchSeededSimulatorTerminal()
        openTheCurrentSessionsGrid()
        app.buttons["terminal.navigation.session-action.rename"].tap()

        let alert = app.alerts["Rename Session"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Rename didn't ask for a name")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 2))
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        field.typeText("work")
        alert.buttons["terminal.navigation.rename.save"].firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        let renamed = NSPredicate { _, _ in header.label == "work" }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: renamed, object: nil)], timeout: 8), .completed,
                       "the header still reads \(header.label)")
        XCTAssertTrue(app.buttons["terminal.navigation.session-action.close"].exists, "the menu left the session's grid")
        attach(app.screenshot(), name: "session-renamed")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertEqual(app.buttons["terminal.navigation.title.session"].label, "work", "the title kept the old name")
    }

    /// With another client on the session, Detach Others is on; it detaches that client and turns off again.
    func testDetachOthersDetachesTheSessionsOtherClients() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS"] = "1"
        launchSeededSimulatorTerminal()
        openTheCurrentSessionsGrid()
        let detach = app.buttons["terminal.navigation.session-action.detach-others"]
        let enabled = NSPredicate(format: "isEnabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: enabled, evaluatedWith: detach)], timeout: 5), .completed,
                       "Detach Others is off with another client attached")
        detach.tap()
        let disabled = NSPredicate(format: "isEnabled == false")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: disabled, evaluatedWith: detach)], timeout: 5), .completed,
                       "Detach Others is still on with no other client left")
        XCTAssertTrue(app.buttons["terminal.navigation.session-action.close"].exists, "the menu left the session's grid")
    }

    /// A drag up a long list of windows scrolls it and never shows a row's Edit.
    func testAVerticalDragScrollsTheWindowsWithoutShowingEdit() {
        let windows = (0..<12).map { #"{"id":\#($0),"index":\#($0),"name":"window-\#($0)","panes":[\#($0)]}"# }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = "[" + windows.joined(separator: ",") + "]"
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let first = app.buttons["terminal.navigation.window.window-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 3), "no windows in the menu")
        let last = app.buttons["terminal.navigation.window.window-11"]
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        func lastIsInView() -> Bool { last.exists && menu.frame.contains(CGPoint(x: last.frame.midX, y: last.frame.midY)) }
        XCTAssertFalse(lastIsInView(), "the list is short enough to show every window")
        for _ in 0..<3 where !lastIsInView() { first.swipeUp() }
        XCTAssertTrue(lastIsInView(), "a drag up didn't scroll the windows")
        let edits = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH '.edit'"))
        XCTAssertEqual(edits.count, 0, "a vertical drag showed Edit")

        // In a list that scrolls, a sideways swipe still opens a row on Edit rather than scrolling.
        last.swipeLeft()
        XCTAssertTrue(app.buttons["terminal.navigation.window.window-11.edit"].waitForExistence(timeout: 3),
                      "a swipe left in a scrolling list didn't show Edit")
    }

    /// Split on the panes of a window that isn't on screen goes to that window, so the split is seen. (The simulated
    /// server doesn't split panes; the adapter's tests check which pane the split names.)
    func testSplitFromAnotherWindowsPanesGoesToThatWindow() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)
        app.buttons["terminal.navigation"].tap()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "no logs window in the menu")
        logs.tap()
        let split = app.buttons["terminal.navigation.split-right"]
        XCTAssertTrue(split.waitForExistence(timeout: 3), "no split row")
        split.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 3))
        let shown = NSPredicate { _, _ in title.label.contains("logs") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 5), .completed,
                       "the split didn't show logs: \(title.label)")
    }

    /// Windows often share a name, as tmux names them after their command: a swipe opens only the row swiped.
    func testASwipeOpensOnlyItsRowAmongRowsOfTheSameName() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"zsh","panes":[0,1]},{"id":1,"index":1,"name":"zsh","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let rows = app.buttons.matching(identifier: "terminal.navigation.window.zsh")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no zsh windows in the menu")
        XCTAssertEqual(rows.count, 2)
        rows.element(boundBy: 1).swipeLeft()
        let edits = app.buttons.matching(identifier: "terminal.navigation.window.zsh.edit")
        XCTAssertTrue(edits.firstMatch.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        XCTAssertEqual(edits.count, 1, "a swipe opened every row of the same name")
    }

    /// A window's Move takes a number: its own keeps Move off, a free one moves it, and one another window has swaps
    /// the two. The menu stays on the window's grid, and the windows show their new numbers.
    func testWindowMoveSwapsWithATakenIndex() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        app.buttons["terminal.navigation"].tap()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3), "no logs window in the menu")
        logs.swipeLeft()
        let edit = app.buttons["terminal.navigation.window.logs.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        edit.tap()
        let move = app.buttons["terminal.navigation.window-action.move"]
        XCTAssertTrue(move.waitForExistence(timeout: 3), "no window grid")
        XCTAssertTrue(move.isEnabled, "Move is off for a numbered window")
        move.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Move didn't ask for a number")
        XCTAssertEqual(alert.label, "Move 3: logs")
        XCTAssertTrue(alert.staticTexts["Enter the window's new number. If another window has it, the two swap."].exists)
        let field = alert.textFields.firstMatch
        let confirm = alert.buttons["terminal.navigation.move.confirm"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 2), "no number field")
        XCTAssertFalse(confirm.isEnabled, "Move is on with an empty field")
        field.typeText("3")
        XCTAssertFalse(confirm.isEnabled, "Move is on for the window's own number")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        field.typeText("0")
        XCTAssertTrue(confirm.isEnabled, "Move is off for window-0's number")
        confirm.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))

        // Still the window's grid, which follows the window to its new number.
        XCTAssertTrue(app.buttons["terminal.navigation.window-action.move"].waitForExistence(timeout: 3), "Move left the grid")
        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        let renumbered = NSPredicate { _, _ in header.label == "0: logs" }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: renumbered, object: nil)], timeout: 5), .completed,
                       "the header reads \(header.label)")
        func assertRows(_ rows: [(String, String)]) {
            for (name, label) in rows {
                let row = app.buttons["terminal.navigation.window.\(name)"]
                XCTAssertTrue(row.waitForExistence(timeout: 3), "no \(name) row")
                let read = NSPredicate(format: "label BEGINSWITH %@", label)
                XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: read, object: row)], timeout: 5), .completed,
                               "read as \(row.label)")
            }
        }
        app.buttons["terminal.navigation.back"].tap()
        assertRows([("logs", "0: logs"), ("window-0", "3: window-0")])
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.label.hasSuffix("window-0"), "the swap changed the window on screen: \(title.label)")

        // A free number moves it there: tmux adds the window's new place and closes its old one, and the window
        // stays, on its grid, under its new number.
        logs.swipeLeft()
        XCTAssertTrue(edit.waitForExistence(timeout: 3), "a swipe left didn't show Edit")
        edit.tap()
        XCTAssertTrue(move.waitForExistence(timeout: 3), "no window grid")
        move.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 3), "Move didn't ask for a number")
        XCTAssertEqual(alert.label, "Move 0: logs")
        alert.textFields.firstMatch.typeText("5")
        let freeConfirm = alert.buttons["terminal.navigation.move.confirm"].firstMatch
        XCTAssertTrue(freeConfirm.isEnabled, "Move is off for a free number")
        freeConfirm.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        let moved = NSPredicate { _, _ in header.exists && header.label == "5: logs" }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5), .completed,
                       "the header reads \(header.label)")
        XCTAssertTrue(app.buttons["terminal.navigation.window-action.move"].exists, "the move left the window's grid")
        app.buttons["terminal.navigation.back"].tap()
        assertRows([("logs", "5: logs"), ("window-0", "3: window-0")])
    }

    /// With the terminal's keyboard up, Move's alert takes the keyboard for its W:P field, so what's typed never
    /// reaches the shell; Cancel and Move each give the keyboard back to the terminal.
    func testTheMoveAlertTakesTheKeyboardAndGivesItBack() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        continuePastKeyboardTutorial()
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "the terminal's keyboard isn't up")

        app.buttons["terminal.navigation"].tap()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 3), "window-0 needs two panes")
        rows.element(boundBy: 1).tap()
        let move = app.buttons["terminal.navigation.pane-action.move"]
        XCTAssertTrue(move.waitForExistence(timeout: 3), "no pane grid")
        let alert = app.alerts.firstMatch

        func typeIntoTheAlert(_ text: String) {
            move.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 3), "Move didn't ask for W:P")
            // The terminal stays the keyboard's owner to return to, but lets go of it while the alert is up.
            XCTAssertTrue(waitForKeyboard(owner: nil, terminalFirstResponder: false), "the terminal kept the keyboard under the alert")
            let field = alert.textFields.firstMatch
            field.typeText(text)
            XCTAssertEqual(field.value as? String, text, "what was typed missed the field")
        }

        typeIntoTheAlert("3:0")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "Cancel didn't give the keyboard back")

        typeIntoTheAlert("3:0")
        alert.buttons["terminal.navigation.move.confirm"].firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "Move didn't give the keyboard back")
    }

    /// A pane's actions are a grid of tiles in a menu 16 points clear of the screen's sides: four a row on a phone
    /// held upright, Close starting the next row under Go to. At the largest text size the labels still fit.
    func testThePaneGridFlowsItsTilesAtTheMenusWidth() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#

        func openFirstPanesGrid() {
            launchSeededSimulatorTerminal()
            app.buttons["terminal.navigation"].tap()
            let window = app.buttons["terminal.navigation.window.window-0"]
            XCTAssertTrue(window.waitForExistence(timeout: 3), "no window in the menu")
            window.tap()
            let rows = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
            ))
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
            rows.element(boundBy: 0).tap()
        }

        openFirstPanesGrid()
        let tiles = ["open", "zoom", "rename", "move", "close"].map { app.buttons["terminal.navigation.pane-action.\($0)"] }
        XCTAssertTrue(tiles[0].waitForExistence(timeout: 3), "no pane grid")
        for tile in tiles { XCTAssertTrue(tile.exists, tile.identifier) }
        XCTAssertTrue(tiles[3].isEnabled, "Move is on with another pane to join")
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu.header"].exists, "no grid header")

        let screen = app.windows.firstMatch.frame.width
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"].frame
        XCTAssertEqual(menu.width, min(340, max(280, screen - 32)), accuracy: 1, "menu \(menu) on a \(screen) pt screen")
        if screen >= 375, screen < 500 {
            for tile in tiles[1...3] {
                XCTAssertEqual(tile.frame.minY, tiles[0].frame.minY, accuracy: 1, "\(tile.identifier) left the first row")
            }
            XCTAssertGreaterThan(tiles[4].frame.minY, tiles[0].frame.maxY, "Close didn't start the next row")
            XCTAssertEqual(tiles[4].frame.minX, tiles[0].frame.minX, accuracy: 1, "Close isn't under Go to")
        }
        attach(app.screenshot(), name: "pane-grid")

        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        openFirstPanesGrid()
        XCTAssertTrue(tiles[4].waitForExistence(timeout: 3), "no pane grid at the largest text size")
        attach(app.screenshot(), name: "pane-grid-largest-text")
    }

    /// With a menu open, another part of the title swaps it at once; the part that opened it closes it.
    func testAnotherTitlePartSwapsTheOpenMenu() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitForExistence(timeout: 2))

        app.buttons["terminal.navigation.title"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.window.logs"].waitForExistence(timeout: 2),
                      "the window segment closed the panes menu instead of opening the windows")
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.exists)

        app.buttons["terminal.navigation.title"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2), "tapping the open part again didn't close the menu")
    }

    func testLongTitlesTruncateTheSessionFirst() {
        // The session and window names are the same length, so a session narrower than the window was cut first.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"a-very-long-window-name-that-runs-past-the-row","panes":[0,1]}]"#
        launchSeededSimulatorTerminal(sessionName: "a-very-long-sessio-name-that-runs-past-the-row")
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        attach(app.screenshot(), name: "long-titles")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(pane.frame.width, 0)
        XCTAssertTrue(window.contains(pane.frame), "the pane segment left the window: \(pane.frame)")
        let session = app.buttons["terminal.navigation.title.session"]
        let windowTitle = app.buttons["terminal.navigation.title"]
        XCTAssertLessThan(session.frame.width, windowTitle.frame.width, "the session didn't truncate first")
        // 45 monospaced characters run well past 300pt at this size; a narrower label is cut.
        XCTAssertLessThan(session.frame.width, 300, "the session wasn't truncated: \(session.frame)")
    }

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
