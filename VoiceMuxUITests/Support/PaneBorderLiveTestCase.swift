import Foundation
import XCTest

/// Shared steps for the live tests of panes in a tmux window with `pane-border-status` on (the
/// `PaneBorder*Live*` files). They run through `scripts/voicemux_live_ui_test_with_cleanup.sh` and skip without it.
///
/// The border bar takes a row of each pane's layout cell, so a pane's tmux rows are one less than the cell it is laid
/// out in; on TestFlight build 504384 that mismatch left a pane's first frame unmatched and its keys refused. Each
/// test attaches its own `voicemux-latency-border-<uuid>` session, recorded in the harness's cleanup manifest, and
/// sets every shell's prompt to "$ " so no user or host name reaches the output.
class PaneBorderLiveTestCase: VoiceMuxUITestCase {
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
    private var expectedHostKey: String?
    /// The live server's tmux, as the harness configures it.
    private(set) var tmux = "tmux"

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard harness.runDirectory != nil, harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("Run the live pane border tests through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux session as soon as it ends; a running app would reattach.
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
        super.tearDown()
    }

    // MARK: Windows with the border on

    /// Window `bw1`: the attached pane 1 plus two new panes, zoomed on pane 1; window `bw2`: two new panes, zoomed on
    /// its first. `pane-border-status` is `position` (top or bottom) in both, and pane 2 of `bw1` has 300 lines of
    /// output so it has history to show.
    func makeBorderWindows(position: String) {
        typeIntoTerminal("export PS1='$ '; clear")
        let prompt = "\" export PS1='\\$ '; clear\" Enter"
        typeIntoTerminal(
            "\(tmux) rename-window bw1 \\; set -w pane-border-status \(position) \\; "
                + "set -w pane-border-format ' p#{pane_index} ' \\; split-window -d \\; split-window -d \\; "
                + "send-keys -t :bw1.2 \" export PS1='\\$ '; clear; seq 1 300\" Enter \\; "
                + "send-keys -t :bw1.3 \(prompt) \\; resize-pane -Z \\; "
                + "new-window -d -n bw2 \\; set -w -t :bw2 pane-border-status \(position) \\; "
                + "split-window -d -t :bw2 \\; send-keys -t :bw2.1 \(prompt) \\; "
                + "send-keys -t :bw2.2 \(prompt) \\; resize-pane -Z -t :bw2.1"
        )
        // tmux applies the layout and the border in its own time; the next step waits for input on top of this.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        hideKeyboard()
    }

    // MARK: Checks

    /// After `step`, the focused pane takes keys: input is ready within 6 s, and a typed `clear; echo` of a marker
    /// shows in the pane's top rows within 5 s.
    func assertPaneTakesKeys(after step: String, file: StaticString = #filePath, line: UInt = #line) {
        let marker = "VMBORDER" + step.filter { $0.isLetter || $0.isNumber }.uppercased()
        let ready = app.descendants(matching: .any)["terminal.input.ready"].firstMatch
        guard ready.waitToExist(timeout: 6) else {
            let failed = app.staticTexts.matching(identifier: "terminal.status.failed").firstMatch.exists
            XCTFail("\(step): the pane's input never became ready (failure panel shown: \(failed))", file: file,
                    line: line)
            return
        }
        typeIntoTerminal("clear; echo \(marker)")
        let rows = app.descendants(matching: .any)["terminal.pane.rows"].firstMatch
        let deadline = Date().addingTimeInterval(5)
        var shown = false
        while !shown, Date() < deadline {
            shown = ((rows.exists ? rows.value as? String : nil) ?? "").contains(marker)
            if !shown { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        }
        XCTAssertTrue(shown, "\(step): the typed marker never showed in the pane", file: file, line: line)
        hideKeyboard()
    }

    // MARK: Navigation

    /// Opens the window's panes and taps the go-to arrow of the one whose label starts with `prefix` ("2: ").
    func goToPane(_ prefix: String, file: StaticString = #filePath, line: UInt = #line) {
        let pane = app.buttons["terminal.navigation.title.pane"]
        guard pane.waitToExist(timeout: 5) else { return XCTFail("no pane segment", file: file, line: line) }
        pane.tap()
        tapGoTo(prefix, in: "this window", file: file, line: line)
    }

    /// Opens the session's windows from the title's window part (the navigation button may open History), then
    /// `window`'s panes, and taps the go-to arrow of the pane whose label starts with `prefix`.
    func goToPane(_ prefix: String, inWindow window: String, file: StaticString = #filePath, line: UInt = #line) {
        let windowPart = app.buttons["terminal.navigation.title"]
        guard windowPart.waitToExist(timeout: 5) else { return XCTFail("no window part", file: file, line: line) }
        windowPart.tap()
        let row = app.buttons["terminal.navigation.window.\(window)"]
        guard row.waitToExist(timeout: 3) else { return XCTFail("no window \(window)", file: file, line: line) }
        row.tap()
        tapGoTo(prefix, in: window, file: file, line: line)
    }

    private func tapGoTo(_ prefix: String, in window: String, file: StaticString, line: UInt) {
        let paneRow = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.pane.' AND NOT identifier ENDSWITH '.connect' "
                + "AND label BEGINSWITH %@", prefix
        )).firstMatch
        guard paneRow.waitToExist(timeout: 3) else {
            return XCTFail("no row for pane \(prefix) in \(window)", file: file, line: line)
        }
        let connect = app.buttons[paneRow.identifier + ".connect"]
        guard connect.waitToExist(timeout: 2) else {
            return XCTFail("no go-to arrow for pane \(prefix) in \(window)", file: file, line: line)
        }
        connect.tap()
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-latency-border-<uuid>` session and waits for its terminal.
    func startLiveSession() throws {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        tmux = ssh.tmuxExecutablePath ?? "tmux"
        expectedHostKey = fields["expectedHostKey"]
        let session = "voicemux-latency-border-\(UUID().uuidString.lowercased())"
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
        // Turns on the focused pane's rows probe (`terminal.pane.rows`) that the typing check reads.
        app.launchEnvironment["VOICEMUX_TRACE_COMPOSER_PERF"] = "1"
        app.launchArguments += LiveSSHLaunch.skipsFirstRun
        app.launch()
        resumeSavedSession()
    }

    /// Ends the app and launches it again with the same settings, then resumes the session, as after a phone
    /// restart: the app attaches to tmux windows that already have the border on.
    func relaunchAndResume() {
        app.terminate()
        acceptedHostKey = false
        app.launch()
        resumeSavedSession()
    }

    private func resumeSavedSession() {
        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitToExist(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60)
    }

    private func waitForTerminalInput(timeout: TimeInterval) {
        let ready = app.descendants(matching: .any)["terminal.input.ready"]
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ready.exists { return }
            if failed.firstMatch.exists {
                if trustExpectedHostKeyIfAsked() || restartEndedSession() {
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
    private func trustExpectedHostKeyIfAsked() -> Bool {
        guard app.staticTexts["Check this server’s key"].exists else { return false }
        guard let expectedHostKey, !acceptedHostKey else { return acceptedHostKey }
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed").allElementsBoundByIndex
            .map { $0.label }
        guard shown.contains(expectedHostKey) else {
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

    /// The new session does not exist yet, so the app reports it ended; Restart creates it. Only the first open.
    private func restartEndedSession() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-latency-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(
                description: "Cannot record the live tmux session for cleanup; refusing to create it."
            )
        }
        try harness.append("\(session)\n", to: path)
    }

    // MARK: Keyboard

    func typeIntoTerminal(_ command: String) {
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitToExist(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 8))
        }
        // A leading space keeps the command out of the shell's history.
        app.typeText(" \(command)\n")
    }

    /// Puts the keyboard away so the next step starts from the pane alone, as a pane switch usually does.
    func hideKeyboard() {
        let keyboard = app.buttons["terminal.keyboard"]
        if app.keyboards.firstMatch.exists, keyboard.exists { keyboard.tap() }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }
}
