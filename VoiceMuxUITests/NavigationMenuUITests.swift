import XCTest

/// The terminal's one navigation menu: its title and button, its levels, and each row's two targets.
final class NavigationMenuUITests: VoiceMuxUITestCase {
    /// Settings opened from a terminal has the agent's section, as Settings opened from Home does.
    func testSettingsFromATerminalHasTheAgentSection() {
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")

        let agentID = app.textFields["agent.settings.agent-id"]
        scrollSettings { agentID.exists }
        XCTAssertTrue(agentID.exists, "Settings from a terminal has no Agent section")
    }

    /// With no places yet, as before tmux keeps history, the button opens the windows like the title.
    func testTheTitleAndTheButtonOpenTheMenuOnItsWindowsUntilThereIsHistory() {
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitToExist(timeout: 5))
        let width = app.windows.firstMatch.frame.width
        XCTAssertLessThan(title.frame.minX, width / 4, "the title isn't on the leading edge: \(title.frame)")
        XCTAssertGreaterThan(button.frame.midX, width * 3 / 4, "the button isn't under a right thumb: \(button.frame)")
        XCTAssertFalse(app.buttons["terminal.home"].exists, "Home is in the menu now")

        title.tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitToExist(timeout: 3))
        attach(app.screenshot(), name: "menu-windows")
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].exists)
        let window = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'")).firstMatch
        XCTAssertTrue(window.exists, "no window rows")

        // The title opens the window's panes; back returns to the windows.
        window.tap()
        // Both ways to split show at once, as the last row.
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitToExist(timeout: 2))
        XCTAssertTrue(app.buttons["terminal.navigation.split-down"].exists)
        XCTAssertFalse(app.buttons["terminal.navigation.split"].exists, "split no longer takes a tap to show its directions")
        attach(app.screenshot(), name: "menu-panes")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 2))

        // Back from the windows goes up to the server's sessions, the current one connected.
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitToExist(timeout: 2))
        attach(app.screenshot(), name: "menu-sessions")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.home"].waitToExist(timeout: 2))
        XCTAssertFalse(app.buttons["terminal.navigation.back"].exists)
        attach(app.screenshot(), name: "menu-servers")

        // A tap outside closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))

        // With no places, the button opens the windows too, not an empty History.
        button.tap()
        XCTAssertTrue(menu.waitToExist(timeout: 3))
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 2), "it opened History")
        XCTAssertFalse(app.buttons["terminal.navigation.flip"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7)).tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2))

        // The session half opens the server's sessions.
        let session = app.buttons["terminal.navigation.title.session"]
        XCTAssertTrue(session.exists)
        XCTAssertLessThan(session.frame.maxX, title.frame.minX + 1, "the session half isn't before the window half")
        session.tap()
        XCTAssertTrue(menu.waitToExist(timeout: 3))
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitToExist(timeout: 2))
        XCTAssertFalse(app.buttons["terminal.navigation.new-window"].exists)
        attach(app.screenshot(), name: "title-session-opens-sessions")
    }

    /// Home is on every level, at the top right of the menu across from the back chevron, and goes Home.
    func testHomeIsAtTheTopRightOfEveryLevel() {
        launchSeededSimulatorTerminal()
        let button = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(button.waitToExist(timeout: 5))
        button.tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitToExist(timeout: 3))
        let home = app.buttons["terminal.navigation.home"]

        func assertHomeAtTopRight(_ level: String, line: UInt = #line) {
            XCTAssertTrue(home.waitToExist(timeout: 2), "no Home on the \(level)", line: line)
            let menuFrame = menu.frame
            let homeFrame = home.frame
            XCTAssertGreaterThan(homeFrame.midX, menuFrame.maxX - 56, "Home isn't at the right on the \(level): \(homeFrame) in \(menuFrame)", line: line)
            XCTAssertLessThan(homeFrame.midY, menuFrame.minY + 52, "Home isn't at the top on the \(level): \(homeFrame) in \(menuFrame)", line: line)
        }

        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 2))
        assertHomeAtTopRight("windows")
        let window = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'")).firstMatch
        window.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitToExist(timeout: 2))
        assertHomeAtTopRight("panes")
        attach(app.screenshot(), name: "home-on-panes")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 2))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitToExist(timeout: 2))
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
        XCTAssertTrue(button.waitToExist(timeout: 5))
        button.tap()
        let home = app.buttons["terminal.navigation.home"]
        XCTAssertTrue(home.waitToExist(timeout: 3))
        home.tap()
        let session = app.buttons["library.active-session.show"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5), "Home didn't open")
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
            XCTAssertTrue(app.buttons[id].waitToExist(timeout: 5), "\(id) didn't come back with the terminal")
        }
        XCTAssertTrue(app.staticTexts["terminal.status.ready"].waitToExist(timeout: 5), "the session isn't ready")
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
        XCTAssertTrue(composerToggle.waitToExist(timeout: 5))
        composerToggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 3))
        field.tap()
        field.typeText("a draft")

        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        app.buttons["terminal.navigation"].tap()
        XCTAssertTrue(menu.waitToExist(timeout: 3))
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")

        let export = app.buttons["settings.export-logs"]
        scrollSettings { isTappableInSettings(export) }
        XCTAssertTrue(export.isHittable, "Export Logs isn't on screen")
        export.tap()

        let shareSheet = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'ActivityListView' OR identifier == 'UIActivityContentView'")
        ).firstMatch
        XCTAssertTrue(shareSheet.waitToExist(timeout: 8), "no share sheet")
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
            openWindowsMenu()
            XCTAssertTrue(menu.waitToExist(timeout: 3))
            let back = app.buttons["terminal.navigation.back"]
            while back.waitToExist(timeout: 1) { back.tap() }
        }

        openServers()
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 2), "no Settings on the servers")
        XCTAssertLessThan(settings.frame.midX, menu.frame.minX + 56, "Settings isn't at the left: \(settings.frame) in \(menu.frame)")
        XCTAssertLessThan(settings.frame.midY, menu.frame.minY + 52, "Settings isn't at the top: \(settings.frame) in \(menu.frame)")
        let addServer = app.buttons["terminal.navigation.add-server"]
        XCTAssertTrue(addServer.exists, "no + on the servers")
        let server = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'terminal.navigation.server.'")).firstMatch
        XCTAssertGreaterThan(addServer.frame.minY, server.frame.minY, "the + isn't after the servers")
        attach(app.screenshot(), name: "servers-settings-add")

        settings.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        attach(app.screenshot(), name: "settings-over-terminal")
        let done = app.buttons["terminal.settings.done"]
        XCTAssertTrue(done.exists)
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].firstMatch.waitForNonExistence(timeout: 3))

        openServers()
        app.buttons["terminal.navigation.add-server"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.textFields["connection.host"].waitToExist(timeout: 5), "Add Server didn't open")
        attach(app.screenshot(), name: "add-server-over-terminal")
    }

    /// A tap that misses the back chevron by a little still goes back, and a tap anywhere else in the menu never
    /// closes it: only a tap outside the menu does.
    func testANearMissOnBackGoesBackAndNeverClosesTheMenu() {
        launchSeededSimulatorTerminal()
        let button = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(button.waitToExist(timeout: 5))
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        let back = app.buttons["terminal.navigation.back"]
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func openWindows() {
            if !menu.exists { button.tap() }
            XCTAssertTrue(menu.waitToExist(timeout: 3))
            XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 2))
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
        XCTAssertTrue(keyboardToggle.waitToExist(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        continuePastKeyboardTutorial()

        openWindowsMenu()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.waitToExist(timeout: 3))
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
        XCTAssertTrue(keyboardToggle.waitToExist(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        continuePastKeyboardTutorial()

        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        let agentBar = app.descendants(matching: .any)["agent.dock.placeholder"].firstMatch
        let ctrl = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(agentBar.waitToExist(timeout: 5))
        func openPanes() {
            app.buttons["terminal.navigation.title.pane"].tap()
            XCTAssertTrue(menu.waitToExist(timeout: 3), "the panes menu didn't open")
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
        XCTAssertTrue(title.waitToExist(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)

        openWindowsMenu()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitToExist(timeout: 3))
        attach(app.screenshot(), name: "menu-long-name")
        let long = app.buttons["terminal.navigation.window.a-very-long-window-name-that-runs-past-the-menu"]
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertLessThanOrEqual(long.frame.maxX, menu.frame.maxX + 1, "the long name pushed past the menu: \(long.frame)")
        logs.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitToExist(timeout: 2))
        XCTAssertTrue(title.label.hasSuffix("window-0"), "opening a window's panes went to it: \(title.label)")
        app.buttons["terminal.navigation.back"].tap()

        app.buttons["terminal.navigation.window.logs.connect"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.navigation.menu"].waitForNonExistence(timeout: 2))
        let moved = NSPredicate { _, _ in title.label.hasSuffix("logs") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5), .completed,
                       title.label)
    }

    func testThePaneSegmentOpensTheWindowsPanes() {
        launchSeededSimulatorTerminal()
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitToExist(timeout: 5))
        pane.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitToExist(timeout: 2))
    }

    /// Close Pane asks first: Cancel keeps the pane, Close Pane closes it on the simulated tmux server.
    func testClosePaneAsksBeforeClosingThePane() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        openWindowsMenu()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitToExist(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitToExist(timeout: 3), "no panes in the menu")
        let before = rows.count
        XCTAssertGreaterThan(before, 1, "the window needs two panes to close one")

        func askToClose() {
            rows.element(boundBy: 0).tap()
            let close = app.buttons["terminal.navigation.pane-action.close"]
            XCTAssertTrue(close.waitToExist(timeout: 3), "no Close Pane action")
            close.tap()
        }

        askToClose()
        let alert = app.alerts["Close this pane?"]
        XCTAssertTrue(alert.waitToExist(timeout: 3), "Close Pane didn't ask")
        XCTAssertTrue(alert.staticTexts["Anything running in it stops."].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertEqual(rows.count, before, "Cancel closed the pane")

        askToClose()
        XCTAssertTrue(alert.waitToExist(timeout: 3), "Close Pane didn't ask the second time")
        alert.buttons["Close Pane"].tap()
        let closed = NSPredicate { _, _ in rows.count == before - 1 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: closed, object: nil)], timeout: 8), .completed,
                       "the pane stayed after confirming: \(rows.count) of \(before)")
    }

    /// Rename on a pane's grid titles the pane on the simulated tmux server: Save waits for a name tmux takes, and
    /// after it the menu stays on the pane's grid, whose header shows the new name.
    func testRenamePaneFromItsGrid() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]}]"#
        launchSeededSimulatorTerminal()
        openWindowsMenu()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitToExist(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitToExist(timeout: 3), "no panes in the menu")
        rows.element(boundBy: 0).tap()
        let rename = app.buttons["terminal.navigation.pane-action.rename"]
        XCTAssertTrue(rename.waitToExist(timeout: 3), "no pane grid")
        XCTAssertTrue(rename.isEnabled, "Rename is off for a tmux pane")
        rename.tap()

        let alert = app.alerts["Rename Pane"]
        XCTAssertTrue(alert.waitToExist(timeout: 3), "Rename didn't ask for a name")
        // An alert's text field loses its identifier; it's the alert's only one. Save shows as a button in a button.
        let field = alert.textFields.firstMatch
        let save = alert.buttons["terminal.navigation.rename.save"].firstMatch
        XCTAssertTrue(field.waitToExist(timeout: 2))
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
        XCTAssertTrue(keyboardToggle.waitToExist(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        continuePastKeyboardTutorial()
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "the terminal's keyboard isn't up")

        openWindowsMenu()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitToExist(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitToExist(timeout: 3), "no panes in the menu")
        rows.element(boundBy: 0).tap()
        let rename = app.buttons["terminal.navigation.pane-action.rename"]
        XCTAssertTrue(rename.waitToExist(timeout: 3), "no pane grid")
        let alert = app.alerts["Rename Pane"]

        func typeIntoTheAlert(_ text: String) {
            rename.tap()
            XCTAssertTrue(alert.waitToExist(timeout: 3), "Rename didn't ask for a name")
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

    /// A window row swiped left shows Edit, which opens the window's grid under its "N: name"; its Layout opens tmux's
    /// five presets, and a preset closes the menu.
    func testSwipingAWindowShowsEditWhichOpensItsGrid() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4,5]}]"#
        launchSeededSimulatorTerminal()
        openWindowsMenu()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitToExist(timeout: 3), "no logs window in the menu")
        XCTAssertFalse(app.buttons["terminal.navigation.window.logs.edit"].exists, "Edit shows before a swipe")
        logs.swipeLeft()
        let edit = app.buttons["terminal.navigation.window.logs.edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 3), "a swipe left didn't show Edit")
        attach(app.screenshot(), name: "window-edit")
        edit.tap()

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        XCTAssertTrue(header.waitToExist(timeout: 3), "Edit didn't open a grid")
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
        XCTAssertTrue(title.waitToExist(timeout: 5))
        let titleBefore = title.label
        openWindowsMenu()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitToExist(timeout: 3))

        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.session.' AND NOT identifier ENDSWITH '.connect' AND NOT identifier ENDSWITH '.edit'"
        )).firstMatch
        XCTAssertTrue(row.exists, "no session rows")
        let identifier = row.identifier
        XCTAssertFalse(app.buttons["\(identifier).edit"].exists, "Edit shows before a swipe")
        row.swipeLeft()
        let edit = app.buttons["\(identifier).edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 3), "a swipe left didn't show Edit")
        attach(app.screenshot(), name: "session-edit")
        edit.tap()

        let header = app.descendants(matching: .any)["terminal.navigation.menu.header"]
        XCTAssertTrue(header.waitToExist(timeout: 3), "Edit didn't open a grid")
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
        openWindowsMenu()
        XCTAssertTrue(app.buttons["terminal.navigation.new-window"].waitToExist(timeout: 3))
        app.buttons["terminal.navigation.back"].tap()
        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.session.' AND NOT identifier ENDSWITH '.connect' AND NOT identifier ENDSWITH '.edit'"
        )).firstMatch
        XCTAssertTrue(row.waitToExist(timeout: 3), "no session rows")
        row.swipeLeft()
        let edit = app.buttons["\(row.identifier).edit"]
        XCTAssertTrue(edit.waitToExist(timeout: 3), "a swipe left didn't show Edit")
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
        XCTAssertTrue(alert.waitToExist(timeout: 3), "Rename didn't ask for a name")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitToExist(timeout: 2))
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

    /// A drag up a long list of windows scrolls it and never shows a row's Edit.
    func testAVerticalDragScrollsTheWindowsWithoutShowingEdit() {
        let windows = (0..<12).map { #"{"id":\#($0),"index":\#($0),"name":"window-\#($0)","panes":[\#($0)]}"# }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = "[" + windows.joined(separator: ",") + "]"
        launchSeededSimulatorTerminal()
        openWindowsMenu()
        let first = app.buttons["terminal.navigation.window.window-1"]
        XCTAssertTrue(first.waitToExist(timeout: 3), "no windows in the menu")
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
        XCTAssertTrue(app.buttons["terminal.navigation.window.window-11.edit"].waitToExist(timeout: 3),
                      "a swipe left in a scrolling list didn't show Edit")
    }

    /// Split on the panes of a window that isn't on screen goes to that window, so the split is seen. (The simulated
    /// server doesn't split panes; the adapter's tests check which pane the split names.)
    func testSplitFromAnotherWindowsPanesGoesToThatWindow() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 5))
        XCTAssertTrue(title.label.hasSuffix("window-0"), title.label)
        openWindowsMenu()
        let logs = app.buttons["terminal.navigation.window.logs"]
        XCTAssertTrue(logs.waitToExist(timeout: 3), "no logs window in the menu")
        logs.tap()
        let split = app.buttons["terminal.navigation.split-right"]
        XCTAssertTrue(split.waitToExist(timeout: 3), "no split row")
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
        openWindowsMenu()
        let rows = app.buttons.matching(identifier: "terminal.navigation.window.zsh")
        XCTAssertTrue(rows.firstMatch.waitToExist(timeout: 3), "no zsh windows in the menu")
        XCTAssertEqual(rows.count, 2)
        rows.element(boundBy: 1).swipeLeft()
        let edits = app.buttons.matching(identifier: "terminal.navigation.window.zsh.edit")
        XCTAssertTrue(edits.firstMatch.waitToExist(timeout: 3), "a swipe left didn't show Edit")
        XCTAssertEqual(edits.count, 1, "a swipe opened every row of the same name")
    }

    /// With the terminal's keyboard up, Move's alert takes the keyboard for its W:P field, so what's typed never
    /// reaches the shell; Cancel and Move each give the keyboard back to the terminal.
    func testTheMoveAlertTakesTheKeyboardAndGivesItBack() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let keyboardToggle = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardToggle.waitToExist(timeout: 5))
        if !app.keyboards.firstMatch.exists { keyboardToggle.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        continuePastKeyboardTutorial()
        XCTAssertTrue(waitForKeyboard(owner: "terminal", terminalFirstResponder: true), "the terminal's keyboard isn't up")

        openWindowsMenu()
        let window = app.buttons["terminal.navigation.window.window-0"]
        XCTAssertTrue(window.waitToExist(timeout: 3), "no window in the menu")
        window.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.element(boundBy: 1).waitToExist(timeout: 3), "window-0 needs two panes")
        rows.element(boundBy: 1).tap()
        let move = app.buttons["terminal.navigation.pane-action.move"]
        XCTAssertTrue(move.waitToExist(timeout: 3), "no pane grid")
        let alert = app.alerts.firstMatch

        func typeIntoTheAlert(_ text: String) {
            move.tap()
            XCTAssertTrue(alert.waitToExist(timeout: 3), "Move didn't ask for W:P")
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

    /// With a menu open, another part of the title swaps it at once; the part that opened it closes it.
    func testAnotherTitlePartSwapsTheOpenMenu() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] =
            #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]"#
        launchSeededSimulatorTerminal()
        let pane = app.buttons["terminal.navigation.title.pane"]
        XCTAssertTrue(pane.waitToExist(timeout: 5))
        pane.tap()
        XCTAssertTrue(app.buttons["terminal.navigation.split-right"].waitToExist(timeout: 2))

        app.buttons["terminal.navigation.title"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.window.logs"].waitToExist(timeout: 2),
                      "the window segment closed the panes menu instead of opening the windows")
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        XCTAssertTrue(menu.exists)

        app.buttons["terminal.navigation.title"].tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 2), "tapping the open part again didn't close the menu")
    }

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
