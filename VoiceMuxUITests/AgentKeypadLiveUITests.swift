import Foundation
import XCTest

/// Opt-in live test: the agent's send_keys sends tmux's keypad keys (KP5, KPEnter, M-KP5, KP.) to a tmux pane by
/// name, so tmux encodes them for the pane's application keypad mode: `ESC O u`, `ESC O M`, `ESC ESC O u`,
/// `ESC O n`. A scripted agent makes the call, approved on its card. It runs through
/// `scripts/voicemux_live_ui_test_with_cleanup.sh` and skips without it.
///
/// The host needs `python3`. The test attaches its own tmux session, `voicemux-agent-live-keypad-<uuid>`, recorded in
/// the harness's cleanup manifest so the harness removes it.
final class AgentKeypadLiveUITests: VoiceMuxUITestCase {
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
            throw XCTSkip("Run the live keypad test through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux session as soon as it ends; a running app would reattach.
        app?.terminate()
        super.tearDown()
    }

    /// A program in application keypad mode reads the keys raw. It names its pane with what it read, which the
    /// navigation menu shows, and prints `VOICEMUX_KEYPAD_ALL_OK` when it was right, which the harness looks for
    /// in the pane; the typed line contains neither.
    func testLiveAgentKeypadKeysReachThePaneAsTmuxEncodesThem() throws {
        let session = try startLiveSession()
        let script = "/tmp/voicemux-keypad-live-\(UUID().uuidString.lowercased()).py"
        typeIntoTerminal(
            "printf %s \(Data(Self.readKeysScript.utf8).base64EncodedString()) | base64 -d > \(script); "
                + "clear; python3 -I \(script); rm -f \(script)"
        )
        continuePastKeyboardTutorial()
        // Raw mode discards what arrived before it, so the agent starts once Python has had time to start.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        recordPaneExpectation(session: session, marker: "VOICEMUX_KEYPAD_ALL_OK")

        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitToExist(timeout: 10), "the terminal has no agent bar")
        dock.tap()
        let run = app.buttons["agent.approval.t1.run"]
        let status = app.staticTexts["agent.tool.t1.status"]
        // A key the app can't read fails the call before it asks: the card's status says why.
        XCTAssertTrue(run.waitToExist(timeout: 15), "send_keys never asked for approval: \(toolCardText())")
        run.tap()
        XCTAssertTrue(
            status.waitForLabel(containing: "done", timeout: 15), "send_keys didn't finish: \(toolCardText())"
        )
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        for _ in 0..<3 where drawer.exists { drawer.swipeDown() }
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "the drawer didn't dock")

        app.buttons["terminal.navigation.title"].tap()
        let window = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.window.' AND NOT identifier ENDSWITH '.connect'"
        )).firstMatch
        XCTAssertTrue(window.waitToExist(timeout: 5), "the navigation menu has no window")
        window.tap()
        let read = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'VMKP_'")).firstMatch
        XCTAssertTrue(read.waitToExist(timeout: 15), "the pane never named itself with what it read")
        XCTAssertTrue(read.label.contains("VMKP_OK"), "the pane read \(read.label)")
    }

    /// Turns on application keypad mode and reads raw for at most 40 s, until the four keys' bytes have come;
    /// names the pane `VMKP_OK` or `VMKP_BAD<hex>` and prints the harness's marker when right.
    private static let readKeysScript = #"""
    import os, select, sys, termios, time, tty
    WANT = b"\x1bOu\x1bOM\x1b\x1bOu\x1bOn"
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    sys.stdout.write("\x1b=")
    sys.stdout.flush()
    got = b""
    end = time.time() + 40
    try:
        tty.setraw(fd)
        while len(got) < len(WANT) and time.time() < end:
            ready, _, _ = select.select([fd], [], [], 0.5)
            if ready:
                got += os.read(fd, 64)
        ready, _, _ = select.select([fd], [], [], 1)
        if ready:
            got += os.read(fd, 64)
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)
        sys.stdout.write("\x1b>")
    title = "VMKP_OK" if got == WANT else "VMKP_BAD" + (got.hex() or "none")
    sys.stdout.write("\x1b]2;" + title + "\x1b\\")
    print(title)
    if got == WANT:
        print("VOICEMUX_KEYPAD_" + "ALL_OK")
    """#

    /// Everything the send_keys card shows, its status and any error, for a failure message.
    private func toolCardText() -> String {
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'agent.tool.t1'"))
        return card.allElementsBoundByIndex.map { $0.label }.filter { !$0.isEmpty }.joined(separator: " / ")
    }

    // MARK: Live SSH

    /// Seeds the live server with a scripted agent, attaches a new `voicemux-agent-live-keypad-<uuid>` session and
    /// waits for its terminal.
    private func startLiveSession() throws -> String {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-agent-live-keypad-\(UUID().uuidString.lowercased())"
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
        // The live app reads the scripted agent too (DEBUG builds), so no ElevenLabs agent is needed.
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = "keypad-keys-on-start"
        app.launch()

        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitToExist(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return session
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
        guard session.range(of: #"^voicemux-agent-live-keypad-[a-z0-9-]+$"#, options: .regularExpression) != nil,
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
