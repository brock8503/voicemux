import XCTest

/// The toolbar's shell history key opens a menu of the focused pane's recent commands, as the alias menus open
/// theirs. A pick puts the command at the prompt without Enter. With the composer open, its row's history key
/// puts a pick in the draft; the shortcut palette's History tab lists the same commands. The key shows only once
/// the pane has commands to list. The simulated server's pane runs zsh, and its history comes from
/// `VOICEMUX_UI_TEST_SHELL_HISTORY`; `VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP` has its shell run one more command and
/// bump `@voicemux-hist`, as the plugin's prompt hook does.
final class ShellHistoryUITests: VoiceMuxUITestCase {
    private static let commands = ["ls -la", "make test", "git status --short"]

    /// Shell history first, so it's on the first page whatever the width.
    private func launch(
        historyDelayMs: Int = 0,
        toolbarKeys: String = "history,escape",
        environment: [String: String] = [:],
        waitsForTheKey: Bool = true
    ) {
        app.launchEnvironment["VOICEMUX_UI_TEST_TOOLBAR_KEYS"] = toolbarKeys
        app.launchEnvironment["VOICEMUX_UI_TEST_SHELL_HISTORY"] = Self.commands.joined(separator: "\u{1e}")
        app.launchEnvironment["VOICEMUX_UI_TEST_SHELL_HISTORY_DELAY_MS"] = String(historyDelayMs)
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        // Without tmux options the simulated server leaves the session's commands unanswered, and the pane's
        // shell is asked of tmux with one.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        for (name, value) in environment { app.launchEnvironment[name] = value }
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitForExistence(timeout: 10))
        if waitsForTheKey {
            XCTAssertTrue(historyKey.waitForExistence(timeout: 15), "the history key never showed")
        }
    }

    /// The toolbar's history key, wherever it sits: the keys close up while it's hidden.
    private var historyKey: XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label == 'Shell History' AND identifier BEGINSWITH 'terminal.toolbar-key.'")
        ).firstMatch
    }

    /// A command in an open history menu, by its title: the menu is UIKit's, whose rows carry no identifiers.
    private func entry(_ newestFirst: Int) -> XCUIElement {
        app.buttons[Self.commands.reversed()[newestFirst]]
    }

    private var receivedInput: XCUIElement {
        app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The menu opens with the commands already read, newest nearest the key, under the shell and server.
    /// With a full history (50 commands, more than the list shows at once) the list opens on the newest, next to
    /// the key, with no scrolling, and its header naming the shell and server is on screen; scrolling up reaches the
    /// oldest. The list is most of the screen wide.
    func testAFullHistoryOpensOnTheNewestCommandWithItsHeader() {
        let fifty = (1...50).map { "command \($0)" }
        launch(environment: ["VOICEMUX_UI_TEST_SHELL_HISTORY": fifty.joined(separator: "\u{1e}")])
        let newest = app.buttons["command 50"]
        openUntil(newest, by: historyKey)
        screenshot("shell-history-fifty")
        XCTAssertTrue(newest.isHittable, "the newest command needs a scroll to reach: \(newest.frame)")
        let screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.contains(newest.frame), "the newest command is off screen: \(newest.frame)")
        XCTAssertLessThan(newest.frame.maxY, historyKey.frame.minY, "the newest isn't above the key")
        let header = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' · last 50'")).firstMatch
        XCTAssertTrue(header.exists, "no header")
        XCTAssertTrue(screen.contains(header.frame) && header.isHittable, "the header is off screen: \(header.frame)")
        let panel = app.descendants(matching: .any)["terminal.shell-history.panel"]
        XCTAssertGreaterThanOrEqual(panel.frame.width, min(screen.width * 0.85, 340), "the list is \(panel.frame.width) wide")
        XCTAssertLessThanOrEqual(newest.frame.height, 44, "a one-line row is \(newest.frame.height) tall")
        let orb = app.buttons["agent.dock.voice"]
        if orb.exists {
            let rows = header.frame.union(newest.frame)
            XCTAssertFalse(rows.intersects(orb.frame), "the list runs under the voice orb: \(rows), \(orb.frame)")
        }

        // Scrolling up goes back to the oldest.
        let oldest = app.buttons["command 1"]
        for _ in 0..<12 where !oldest.isHittable {
            header.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 3))
                .press(forDuration: 0.05, thenDragTo: newest.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        }
        screenshot("shell-history-oldest")
        XCTAssertTrue(oldest.isHittable, "scrolling up never reached the oldest command")
    }

    func testTheMenuListsThePanesCommandsNewestNearestTheKey() {
        launch()
        XCTAssertEqual(historyKey.label, "Shell History")
        let newest = entry(0)
        // Read ahead when the key appeared; a first open may still beat it, as a slow server's would.
        for _ in 0..<3 where !newest.exists {
            historyKey.tap()
            if newest.waitForExistence(timeout: 3) { break }
            dismissMenu()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertTrue(newest.exists, "the menu has no commands")
        XCTAssertEqual(newest.label, "git status --short")
        XCTAssertEqual(entry(2).label, "ls -la")
        let header = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'zsh · ' AND label ENDSWITH ' · last 50'")).firstMatch
        XCTAssertTrue(header.exists, "no shell and server header")
        XCTAssertGreaterThan(newest.frame.minY, entry(2).frame.minY, "the newest isn't nearest the key")
        XCTAssertEqual(historyKey.value as? String, "Open", "the chevron didn't turn while the menu is open")
        screenshot("shell-history-menu")
        dismissMenu()
        let closed = NSPredicate { _, _ in (self.historyKey.value as? String ?? "") != "Open" }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: closed, object: nil)], timeout: 3), .completed,
            "the chevron didn't turn back when the menu closed"
        )
        screenshot("shell-history-closed")
    }

    /// A slow server, though quicker than the cache's 10 s limit: the key waits for the first read, the keys after
    /// it closing up meanwhile, and the palette's History tab says the history is loading.
    func testTheKeyWaitsForTheFirstReadAndThePaletteSaysItsLoading() {
        launch(historyDelayMs: 9_000, waitsForTheKey: false)
        let first = app.buttons["terminal.toolbar-key.0"]
        XCTAssertEqual(first.label, "Escape", "the keys didn't close up while the history key waits")
        XCTAssertFalse(historyKey.exists, "the key showed before there was anything to list")
        screenshot("shell-history-key-waiting")

        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let tab = app.buttons["terminal.shortcuts.tab.history"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "the palette has no History tab")
        tab.tap()
        let note = app.staticTexts["terminal.shortcuts.history.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 3), "the tab didn't say it's loading")
        XCTAssertEqual(note.label, "Loading history…")
        screenshot("shell-history-palette-loading")
        XCTAssertTrue(app.buttons["terminal.shortcuts.history.entry.0"].waitForExistence(timeout: 15))
        app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        XCTAssertTrue(historyKey.waitForExistence(timeout: 10), "the key never showed once the history came")
        XCTAssertEqual(historyKey.identifier, "terminal.toolbar-key.0")
        openMenuWithCommands()
        XCTAssertEqual(entry(0).label, "git status --short")
    }

    /// With the menu open, the pane's shell runs a command and its prompt hook bumps `@voicemux-hist`: the open
    /// menu lists it in place, nearest the key.
    func testACommandRunWhileTheMenuIsOpenAppearsInIt() {
        launch(environment: ["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP": "12000:docker compose up"])
        openMenuWithCommands()
        screenshot("shell-history-before-bump")

        let added = app.buttons["docker compose up"]
        XCTAssertTrue(added.waitForExistence(timeout: 25), "the open menu never listed the new command")
        XCTAssertEqual(historyKey.value as? String, "Open", "the menu closed")
        XCTAssertGreaterThan(added.frame.minY, entry(0).frame.minY, "the new command isn't nearest the key")
        screenshot("shell-history-after-bump")
    }

    /// A server that follows the client's size (`VOICEMUX_UI_TEST_TMUX_REDRAW`, the redraw tests' server) keeps the
    /// session through the history's subscription and reads, and the menu lists the commands: its recapture asks
    /// for the pane's command among its other fields, and must not get the history's answer.
    func testTheMenuWorksOnAServerThatFollowsTheClientsSize() {
        launch(environment: ["VOICEMUX_UI_TEST_TMUX_REDRAW": ""])
        openMenuWithCommands()
        XCTAssertEqual(entry(0).label, "git status --short")
        dismissMenu()
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertFalse(app.descendants(matching: .any)["terminal.status.failed"].exists, "the session ended")
        XCTAssertTrue(historyKey.exists)
    }

    /// The menu lists only commands, even for a pane without the hook; Settings' Set Up Instant History, beside the
    /// Shell History stepper, shows each shell's one line and Copy.
    func testSetUpInstantHistoryIsInSettingsNotTheMenu() {
        launch()
        openMenuWithCommands()
        XCTAssertFalse(shows("instant history").exists, "the menu still offers to set up instant history")
        dismissMenu()

        openSettingsFromTerminal()
        let setUp = app.buttons["settings.shell-history.setup"]
        scrollSettings { setUp.exists && settingsForm.frame.contains(setUp.frame) }
        XCTAssertTrue(setUp.waitForExistence(timeout: 2), "Settings has no Set Up Instant History")
        setUp.tap()
        let line = app.descendants(matching: .any)["settings.shell-history.setup.zsh.line"]
        XCTAssertTrue(line.waitForExistence(timeout: 3), "the zsh line isn't shown")
        XCTAssertTrue(line.label.contains("shell-hook zsh"), line.label)
        XCTAssertTrue(shows("Add to ~/.zshrc").exists, "the zsh line doesn't say where it goes")
        let copy = app.buttons["settings.shell-history.setup.zsh.copy"]
        XCTAssertTrue(copy.exists, "no Copy")
        screenshot("shell-history-set-up")
        copy.tap()
        XCTAssertTrue(shows("Copied").waitForExistence(timeout: 2), "Copy didn't say it copied")
    }

    /// A pane running a program has no history key; the shell pane next to it, with history, has one.
    func testAPaneRunningAProgramHasNoHistoryKey() {
        launch(
            environment: [
                "VOICEMUX_UI_TEST_TMUX_WINDOWS":
                    #"[{"id":0,"index":0,"name":"shell","panes":[0]},{"id":1,"index":1,"name":"editor","panes":[1]}]"#,
                "VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS": #"{"1":"vim"}"#,
            ]
        )
        screenshot("shell-history-shell-pane")

        app.buttons["terminal.navigation"].tap()
        let editor = app.buttons["terminal.navigation.window.editor.connect"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        editor.tap()
        let title = app.buttons["terminal.navigation.title"]
        let moved = NSPredicate { _, _ in title.label.hasSuffix("editor") }
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5), .completed,
            title.label
        )
        XCTAssertTrue(historyKey.waitForNonExistence(timeout: 10), "a pane running vim shows the history key")
        XCTAssertEqual(app.buttons["terminal.toolbar-key.0"].label, "Escape", "the keys didn't close up")
        screenshot("shell-history-program-pane")
    }

    /// Picked with the composer closed, the command is typed at the prompt, and nothing runs it.
    func testAPickTypesTheCommandWithoutEnter() {
        launch()
        openMenuWithCommands()
        entry(1).tap()

        XCTAssertTrue(receivedInput.waitForExistence(timeout: 5), "tmux received nothing")
        let typed = expectation(for: NSPredicate(format: "value == %@", "make test"), evaluatedWith: receivedInput)
        XCTAssertEqual(
            XCTWaiter().wait(for: [typed], timeout: 5), .completed,
            "tmux received \(String(describing: receivedInput.value)), not the command alone"
        )
    }

    /// With the composer open the toolbar gives way to it; its row's history key (there by default) puts a pick
    /// in the draft, and nothing goes to the pane.
    func testAPickFromTheComposerRowGoesIntoTheDraft() {
        launch()
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        let rowKey = app.buttons["terminal.composer.item.0"]
        XCTAssertTrue(rowKey.waitForExistence(timeout: 5), "the composer row has no history key")
        XCTAssertEqual(rowKey.label, "Shell History")

        let newest = app.buttons["git status --short"]
        openUntil(newest, by: rowKey)
        screenshot("shell-history-composer-row")
        newest.tap()

        let drafted = expectation(for: NSPredicate(format: "value == %@", "git status --short"), evaluatedWith: field)
        XCTAssertEqual(
            XCTWaiter().wait(for: [drafted], timeout: 5), .completed, "the draft is \(String(describing: field.value))"
        )
        XCTAssertFalse((receivedInput.value as? String ?? "").contains("git"), "the pick went to the pane")
    }

    /// The shortcut palette's History tab lists the pane's commands newest first; a tap types one at the prompt.
    func testThePalettesHistoryTabPicksACommand() {
        launch(toolbarKeys: "escape,history")
        let escape = app.buttons["terminal.toolbar-key.0"]
        // Near its leading edge: its touch area runs on over the history key's, which a press there would open.
        escape.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).press(forDuration: 1.2)
        let tab = app.buttons["terminal.shortcuts.tab.history"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "the palette has no History tab")
        tab.tap()

        let newest = app.buttons["terminal.shortcuts.history.entry.0"]
        XCTAssertTrue(newest.waitForExistence(timeout: 15), "the History tab lists no commands")
        XCTAssertEqual(newest.label, "git status --short")
        screenshot("shell-history-palette")
        app.buttons["terminal.shortcuts.history.entry.2"].tap()

        XCTAssertTrue(receivedInput.waitForExistence(timeout: 5), "tmux received nothing")
        let typed = expectation(for: NSPredicate(format: "value == %@", "ls -la"), evaluatedWith: receivedInput)
        XCTAssertEqual(
            XCTWaiter().wait(for: [typed], timeout: 5), .completed,
            "tmux received \(String(describing: receivedInput.value)), not the command alone"
        )
    }

    /// Settings' Shell History stepper sets how many commands the menu lists; stepped down from 50 to 40, the open
    /// session's menu says so in its header.
    func testTheSettingsStepperSetsHowManyCommandsTheMenuLists() {
        launch()
        openMenuWithCommands()
        XCTAssertTrue(header(limit: 50).exists, "the menu didn't start at the last 50")
        dismissMenu()

        openSettingsFromTerminal()
        // On iOS 18 the stepper is never hittable and folds its texts into its label, so it's sought on screen and
        // its text found by label, wherever it is exposed.
        let stepper = app.steppers["settings.shellHistoryLimit"]
        scrollSettings { stepper.exists && settingsForm.frame.contains(stepper.frame) }
        XCTAssertTrue(stepper.waitForExistence(timeout: 2), "Settings has no Shell History stepper")
        XCTAssertTrue(shows("Last 50 commands").exists, "the stepper doesn't show the last 50")
        stepper.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(shows("Last 40 commands").waitForExistence(timeout: 3), "the stepper didn't go to 40")
        screenshot("shell-history-limit-setting")
        app.buttons["terminal.settings.done"].tap()

        openMenuWithCommands()
        XCTAssertTrue(header(limit: 40).exists, "the menu's header doesn't read the last 40")
        screenshot("shell-history-menu-last-40")
    }

    // MARK: Helpers

    /// Opens `menu` until `entry` is in it: the history is read ahead, and a first open may beat the read.
    private func openUntil(_ entry: XCUIElement, by menu: XCUIElement) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            menu.tap()
            if entry.waitForExistence(timeout: 3) { return }
            dismissMenu()
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTFail("the menu never listed the commands")
    }

    private func openMenuWithCommands() {
        openUntil(entry(0), by: historyKey)
    }

    /// The open menu's "zsh · <server> · last N" header.
    private func header(limit: Int) -> XCUIElement {
        app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH 'zsh · ' AND label ENDSWITH %@", " · last \(limit)")
        ).firstMatch
    }

    /// An element whose label holds `text`: a text of its own on iOS 26, part of its control's label on iOS 18.
    private func shows(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Settings over the terminal, from the navigation menu's Servers level.
    private func openSettingsFromTerminal() {
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitForExistence(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2), "no Settings on the servers")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5), "Settings didn't open")
    }

    /// A tap high on the screen, outside the open list: it closes the list, or lands on the terminal. A tap that comes
    /// as the list is still opening does nothing, and the next tap, meant for something else, closes it instead, so
    /// it taps again until the history key no longer reads Open.
    private func dismissMenu() {
        let closed = NSPredicate { _, _ in (self.historyKey.value as? String ?? "") != "Open" }
        for _ in 0..<3 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            let wait = XCTNSPredicateExpectation(predicate: closed, object: nil)
            if XCTWaiter().wait(for: [wait], timeout: 2) == .completed { return }
        }
    }
}
