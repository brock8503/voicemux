import Foundation
import XCTest

/// Opt-in live test: Home and End from the toolbar reach a tmux pane as the bytes tmux-256color programs read as
/// khome and kend, `ESC [ 1 ~` and `ESC [ 4 ~`, not the kit's `ESC [ H` and `ESC [ F` (End in less turned on follow
/// mode, and vim typed H or F). It runs through `scripts/voicemux_live_ui_test_with_cleanup.sh` and skips without it.
///
/// The host needs `python3`. The test attaches its own tmux session, `voicemux-latency-homeend-<uuid>`, recorded in
/// the harness's cleanup manifest so the harness removes it.
final class TerminalHomeEndLiveUITests: VoiceMuxUITestCase {
    private struct LiveSSHConfiguration: Decodable {
        var displayName: String?
        let host: String
        var port: String?
        let username: String
        var tmuxExecutablePath: String?
    }

    private var harness: LiveSSHHarness { LiveSSHHarness(testName: name) }
    private var acceptedHostKey = false
    private var restarted = false

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard harness.runDirectory != nil, harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("Run the live Home and End test through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux session as soon as it ends; a running app would reattach.
        app?.terminate()
        super.tearDown()
    }

    /// A program reads End, Home and Shift-Home raw from the toolbar's keys (XCTest's own hardware Home and End
    /// never reach the app on the simulator, as its Escape doesn't). Settings puts Home and End in the toolbar's
    /// first two slots; the default keeps Shift fourth. The program names its pane with what it read, which the
    /// navigation menu shows, and prints `VOICEMUX_HOMEEND_ALL_OK` when all three were right, which the harness
    /// looks for in the pane; the typed line contains neither.
    func testLiveHomeAndEndReachThePaneAsTmux256ColorKeys() throws {
        let session = try startLiveSession()
        let script = "/tmp/voicemux-homeend-live-\(UUID().uuidString.lowercased()).py"
        typeIntoTerminal(
            "printf %s \(Data(Self.readKeysScript.utf8).base64EncodedString()) | base64 -d > \(script); "
                + "clear; python3 -I \(script); rm -f \(script)"
        )
        continuePastKeyboardTutorial()
        let home = app.buttons["terminal.toolbar-key.0"]
        let end = app.buttons["terminal.toolbar-key.1"]
        let shift = app.buttons["terminal.toolbar-key.3"]
        XCTAssertTrue(home.waitToExist(timeout: 5), "the toolbar has no first key")
        for (key, title) in [(home, "Home"), (end, "End"), (shift, "Shift")] {
            XCTAssertTrue(key.label.contains(title), "a toolbar key reads \(key.label), not \(title)")
        }
        // Raw mode discards what arrived before it, so the first key waits until Python has had time to start.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        end.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        home.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        shift.tap()
        home.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        recordPaneExpectation(session: session, marker: "VOICEMUX_HOMEEND_ALL_OK")

        app.buttons["terminal.navigation.title"].tap()
        let window = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'"
        )).firstMatch
        XCTAssertTrue(window.waitToExist(timeout: 5), "the navigation menu has no window")
        window.tap()
        let read = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'VMHE_'")).firstMatch
        XCTAssertTrue(read.waitToExist(timeout: 5), "the pane never named itself with what it read")
        XCTAssertTrue(
            read.label.contains("VMHE_END_OK_HOME_OK_SHIFTHOME_OK"),
            "the pane read \(read.label)"
        )
    }

    /// Reads three keys raw, 8 s at most each, names the pane `VMHE_<key>_<OK or BAD hex>...` and prints the
    /// harness's marker when all three are tmux-256color's.
    private static let readKeysScript = #"""
    import os, select, sys, termios, tty
    WANT = [("END", b"\x1b[4~"), ("HOME", b"\x1b[1~"), ("SHIFTHOME", b"\x1b[1;2H")]
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    got = []
    try:
        tty.setraw(fd)
        for _ in WANT:
            ready, _, _ = select.select([fd], [], [], 8)
            got.append(os.read(fd, 16) if ready else b"")
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
    parts = [n + ("_OK" if g == w else "_BAD" + (g.hex() or "none")) for (n, w), g in zip(WANT, got)]
    title = "VMHE_" + "_".join(parts)
    sys.stdout.write("\x1b]2;" + title + "\x1b\\")
    print(title)
    if all(g == w for (_, w), g in zip(WANT, got)):
        print("VOICEMUX_HOMEEND_" + "ALL_OK")
    """#

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-latency-homeend-<uuid>` session and waits for its terminal.
    private func startLiveSession() throws -> String {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-latency-homeend-\(UUID().uuidString.lowercased())"
        try recordSession(session)

        app.launchEnvironment["VOICEMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = ssh.displayName ?? "Live SSH"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = ssh.host
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_PORT"] = ssh.port ?? "22"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_USERNAME"] = ssh.username
        if let tmux = ssh.tmuxExecutablePath {
            app.launchEnvironment["VOICEMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmux
        }
        // XCTest records the launch environment in the result bundle, so the app reads the credential from the
        // file itself; only the path is passed.
        app.launchEnvironment["VOICEMUX_DEBUG_CREDENTIALS_FILE"] = sshConfigurationPath
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = session
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launch()
        putHomeAndEndInTheToolbar()

        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitToExist(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return session
    }

    /// Sets the toolbar's first two keys to Home and End in Settings, as someone would; the live app reads no
    /// UI-test toolbar seed.
    private func putHomeAndEndInTheToolbar() {
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 15), "Home has no Settings button")
        settings.tap()
        let toolbarKeys = app.buttons["settings.toolbar-keys"]
        if !toolbarKeys.waitToExist(timeout: 1) {
            _ = scrollSettings { toolbarKeys.exists }
        }
        toolbarKeys.tap()
        for (slot, title) in [(0, "Home"), (1, "End")] {
            let picker = app.buttons["settings.toolbar-keys.slot.\(slot)"]
            XCTAssertTrue(picker.waitToExist(timeout: 2), "the toolbar settings have no key \(slot + 1)")
            picker.tap()
            let option = app.collectionViews.buttons[title].firstMatch
            var swipes = 0
            while !(option.waitToExist(timeout: 1) && option.isHittable), swipes < 3 {
                app.collectionViews.firstMatch.swipeUp()
                swipes += 1
            }
            option.tap()
            XCTAssertEqual(picker.value as? String, title)
        }
        app.navigationBars["Toolbar & Composer"].buttons.firstMatch.tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
    }

    private func waitForTerminalInput(timeout: TimeInterval, expectedHostKey: String?) {
        let deadline = Date().addingTimeInterval(timeout)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        while Date() < deadline {
            if app.descendants(matching: .any)["terminal.input.ready"].exists { return }
            if failed.firstMatch.exists {
                if trustExpectedHostKeyIfAsked(expectedHostKey) || restartEndedSession() {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                    continue
                }
                XCTFail(failed.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }.joined(separator: " / "))
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("Timed out waiting for the live terminal's input.")
    }

    /// Trusts the server's key only when the panel shows the fingerprint the harness expects.
    private func trustExpectedHostKeyIfAsked(_ expected: String?) -> Bool {
        guard app.staticTexts["Check this server’s key"].exists else { return false }
        guard let expected, !acceptedHostKey else { return acceptedHostKey }
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed")
            .allElementsBoundByIndex.map { $0.label }
        guard shown.contains(expected) else {
            XCTFail("Refusing to trust a host key other than the expected fingerprint.")
            return false
        }
        let trust = app.buttons["terminal.status.hostKey.updateTrust"].exists
            ? app.buttons["terminal.status.hostKey.updateTrust"]
            : app.buttons["Trust Server"]
        guard trust.waitToExist(timeout: 2) else { return false }
        trust.tap()
        acceptedHostKey = true
        return true
    }

    /// The new session does not exist yet, so the app reports it ended; Restart creates it.
    private func restartEndedSession() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-latency-homeend-[a-z0-9-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(
                description: "Cannot record the live tmux session for cleanup; refusing to create it."
            )
        }
        try harness.append("\(session)\n", to: path)
    }

    /// Asks the harness to capture the session's first pane, history included, when the test ends and fail the
    /// run unless it contains `marker`.
    private func recordPaneExpectation(session: String, marker: String) {
        guard let path = harness.recordPath("expectations") else {
            XCTFail("Live tmux expectations need the cleanup harness's run directory.")
            return
        }
        do {
            try harness.append("pane-index-history-contains\t\(session)\t1\t\(marker)\n", to: path)
        } catch {
            XCTFail("Failed to record the pane expectation: \(error)")
        }
    }

    private func typeIntoTerminal(_ command: String) {
        waitForLiveTerminalInputReady(timeout: 10)
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitToExist(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        }
        // A leading space keeps the command out of the shell's history.
        app.typeText(" \(command)\n")
    }
}
