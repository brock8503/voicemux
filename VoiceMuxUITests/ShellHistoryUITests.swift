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
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].waitToExist(timeout: 10))
        if waitsForTheKey {
            XCTAssertTrue(historyKey.waitToExist(timeout: 15), "the history key never showed")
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

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
        XCTAssertTrue(tab.waitToExist(timeout: 5), "the palette has no History tab")
        tab.tap()
        let note = app.staticTexts["terminal.shortcuts.history.note"]
        XCTAssertTrue(note.waitToExist(timeout: 3), "the tab didn't say it's loading")
        XCTAssertEqual(note.label, "Loading history…")
        screenshot("shell-history-palette-loading")
        XCTAssertTrue(app.buttons["terminal.shortcuts.history.entry.0"].waitToExist(timeout: 15))
        app.otherElements["terminal.screen"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()

        XCTAssertTrue(historyKey.waitToExist(timeout: 10), "the key never showed once the history came")
        XCTAssertEqual(historyKey.identifier, "terminal.toolbar-key.0")
        openMenuWithCommands()
        XCTAssertEqual(entry(0).label, "git status --short")
    }

    // MARK: Helpers

    /// Opens `menu` until `entry` is in it: the history is read ahead, and a first open may beat the read.
    private func openUntil(_ entry: XCUIElement, by menu: XCUIElement) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            menu.tap()
            if entry.waitToExist(timeout: 3) { return }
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
        XCTAssertTrue(button.waitToExist(timeout: 5))
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 2), "no Settings on the servers")
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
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
