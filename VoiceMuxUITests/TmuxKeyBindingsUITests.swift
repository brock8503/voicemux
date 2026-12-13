import XCTest

/// The server's own tmux key bindings work from the keyboard: with `set -g prefix C-a`, Ctrl+A then | splits the
/// pane and Ctrl+A then c opens a window, as that config binds them, while Ctrl+B is just a key for the pane.
final class TmuxKeyBindingsUITests: VoiceMuxUITestCase {
    private func launchWithCustomKeys() {
        if app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] == nil {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"main","panes":[0]}]"#
        }
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_KEYS"] = "custom"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        launchSeededSimulatorTerminal()
        let read = NSPredicate { [unowned self] _, _ in self.logLines(of: "tmuxKeys.read").count >= 1 }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: read, evaluatedWith: nil)], timeout: 10), .completed,
                       "the session never read the server's key bindings")
        let keyboard = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        keyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    }

    /// The `event` lines of `terminal.log.events`, oldest first.
    private func logLines(of event: String) -> [String] {
        let probe = app.descendants(matching: .any)["terminal.log.events"].firstMatch
        guard probe.exists, let value = probe.value as? String else { return [] }
        return value.split(separator: "\n").map(String.init).filter { $0.contains(" \(event) ") }
    }

    private var receivedInput: String {
        let probe = app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
        return probe.exists ? (probe.value as? String ?? "") : ""
    }

    private func wait(_ what: String, timeout: TimeInterval = 5, until condition: @escaping () -> Bool) {
        let met = NSPredicate { _, _ in condition() }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: met, evaluatedWith: nil)], timeout: timeout), .completed, what)
    }

    private var windowTitle: XCUIElement { app.buttons["terminal.navigation.title"] }

    /// The panes of `window`, from the navigation menu.
    private func paneRows(of window: String) -> XCUIElementQuery {
        app.buttons["terminal.navigation"].tap()
        let row = app.buttons["terminal.navigation.window.\(window)"]
        XCTAssertTrue(row.waitForExistence(timeout: 3), "no \(window) window in the menu")
        row.tap()
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect'"
        ))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3), "no panes in the menu")
        return rows
    }

    /// XCTest drops the modifier of the first hardware key it types after the keyboard comes up, and on a loaded
    /// simulator sometimes of the first modified key after that too, so a plain key goes first and then Ctrl+B,
    /// which isn't this server's prefix, until it reaches the pane with its Ctrl. A test's first Ctrl+A is then
    /// the prefix, not a plain a.
    private func warmUpHardwareKeyboard() {
        typePlainWarmUpKey()
        for _ in 0..<3 {
            app.typeKey("b", modifierFlags: .control)
            wait("the warm-up Ctrl+B didn't reach the pane: \(receivedInput)") {
                self.receivedInput.hasSuffix(#"\x02"#) || self.receivedInput.hasSuffix("b")
            }
            if receivedInput.hasSuffix(#"\x02"#) { return }
        }
        XCTFail("XCTest kept dropping Ctrl: \(receivedInput)")
    }

    /// The plain key, typed again if it never arrives. On a loaded simulator one look at the input probe can take
    /// 4 s, so a single 5 s wait saw it only twice.
    private func typePlainWarmUpKey() {
        for _ in 0..<3 {
            app.typeKey("w", modifierFlags: [])
            let arrived = XCTWaiter().wait(for: [expectation(
                for: NSPredicate { [unowned self] _, _ in self.receivedInput.hasSuffix("w") }, evaluatedWith: nil
            )], timeout: 15)
            if arrived == .completed { return }
        }
        XCTFail("the warm-up key didn't reach the pane: \(receivedInput)")
    }

    private func save(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTheServersPrefixSplitsAndOpensWindowsAndCtrlBGoesToThePane() {
        launchWithCustomKeys()
        warmUpHardwareKeyboard()
        save("before")

        // Ctrl+B isn't this server's prefix: it and the key after it go to the pane as typed.
        app.typeKey("b", modifierFlags: .control)
        app.typeText("c")
        wait("Ctrl+B c didn't reach the pane: \(receivedInput)") { self.receivedInput.hasSuffix(#"\x02c"#) }

        // Ctrl+A | splits the pane and Ctrl+A c opens a window, tmux's zsh; none of the keys reaches a pane.
        let typedBefore = receivedInput
        app.typeKey("a", modifierFlags: .control)
        app.typeText("|")
        app.typeKey("a", modifierFlags: .control)
        app.typeText("c")
        wait("Ctrl+A c didn't open a window: \(windowTitle.label)") {
            self.windowTitle.exists && self.windowTitle.label.contains("zsh")
        }
        save("new-window")
                XCTAssertEqual(receivedInput, typedBefore, "a bound key reached the pane")
        XCTAssertEqual(paneRows(of: "main").count, 2, "Ctrl+A | didn't split main")
        save("split")
    }

    /// The config's `confirm-before kill-pane` asks with the app's own close confirmation.
    func testConfirmBeforeKillPaneAsksWithTheAppsConfirmation() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"main","panes":[0,1]}]"#
        launchWithCustomKeys()
        warmUpHardwareKeyboard()

        app.typeKey("a", modifierFlags: .control)
        app.typeText("x")
        let close = app.buttons["tmuxBinding.close.confirm"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5),
                      "Ctrl+A x didn't ask before closing the pane: \(receivedInput)")
        save("confirm")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 3))
        XCTAssertEqual(paneRows(of: "main").count, 1, "Close Pane left both panes")
    }

    /// Ctrl+A d goes back to Home, as the app's Home button does; the session stays on the server.
    func testDetachGoesHome() {
        launchWithCustomKeys()
        warmUpHardwareKeyboard()

        app.typeKey("a", modifierFlags: .control)
        app.typeText("d")
        let server = app.descendants(matching: .any).matching(identifier: "library.server.row").firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5), "Ctrl+A d didn't go Home: \(receivedInput)")
        XCTAssertFalse(app.buttons["terminal.keyboard"].exists, "the terminal is still up")
        save("home")
    }

    /// Ctrl+A H, bound `-r` to `resize-pane -L 5`, moves the border between the panes: the left pane is 5 cells
    /// narrower, and a second H within the repeat time, with no prefix, moves it 5 more.
    func testResizeInOneDirectionMovesTheBorder() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"main","panes":[0,1]}]"#
        // A loaded simulator can take 680 ms to type one key, past tmux's default 500 ms, so the second H would
        // reach the pane as text; a server set to repeat-time 3000 keeps the two presses one repeat.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REPEAT_TIME"] = "3000"
        launchWithCustomKeys()
        warmUpHardwareKeyboard()
        var before = 0
        wait("pane 0 never reported its size: \(logLines(of: "pane.resized"))") {
            before = self.tmuxColumns(of: "0") ?? 0
            return before > 0
        }

        app.typeKey("a", modifierFlags: .control)
        app.typeText("H")
        app.typeText("H")
        wait("Ctrl+A H H didn't make pane 0 ten cells narrower than \(before): \(tmuxColumns(of: "0") ?? 0)") {
            self.tmuxColumns(of: "0") == before - 10
        }
        save("resized")
    }

    /// The columns tmux last gave the pane numbered `pane`, from the newest `pane.resized` line.
    private func tmuxColumns(of pane: String) -> Int? {
        guard let line = logLines(of: "pane.resized").last(where: { $0.contains(" pane=\(pane) ") }),
              let cells = line.split(separator: " ").first(where: { $0.hasPrefix("tmux_cells=") })
        else { return nil }
        return Int(cells.dropFirst("tmux_cells=".count).split(separator: "x").first ?? "")
    }
}
