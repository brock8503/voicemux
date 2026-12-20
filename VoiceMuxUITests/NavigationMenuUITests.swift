import XCTest

/// The terminal's one navigation menu: its title and button, its levels, and each row's two targets.
final class NavigationMenuUITests: VoiceMuxUITestCase {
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

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
