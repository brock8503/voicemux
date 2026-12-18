import Foundation
import XCTest

/// Opt-in live test: under tmux's `detach-on-destroy off`, another tmux client kills the session the app has open, and
/// tmux moves the app's client to another session instead of ending it. The app shows the session ended at once, as it
/// does when tmux ends the client, and never shows the other session under the killed one's name. It runs through
/// `scripts/voicemux_live_ui_test_with_cleanup.sh` and skips without it.
///
/// The commands are typed into the pane's shell, so they come from a tmux client other than the app's control client,
/// as a laptop's would. Both session names are recorded in the harness's cleanup manifest.
final class TmuxOutsideSwitchLiveUITests: VoiceMuxUITestCase {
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
            throw XCTSkip("Run the live rename test through scripts/voicemux_live_ui_test_with_cleanup.sh.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux sessions as soon as it ends; a running app would reattach.
        app?.terminate()
        super.tearDown()
    }

    func testLiveAKilledSessionTmuxMovedTheClientFromShowsItEnded() throws {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let (ssh, session) = try startLiveSession(fields: fields)
        let other = "\(session)-other"
        try recordSession(other)
        let tmux = ssh.tmuxExecutablePath ?? "tmux"

        typeIntoTerminal(
            "\(tmux) new-session -d -s '\(other)' -n moved-here; "
                + "\(tmux) set-option -g detach-on-destroy off; \(tmux) kill-session -t '=\(session)'"
        )

        let title = app.buttons["terminal.navigation.title.session"]
        let ended = app.staticTexts["Session Ended"]
        let deadline = Date().addingTimeInterval(10)
        var showedOther = false
        while Date() < deadline, !ended.exists {
            if title.exists, title.label == other { showedOther = true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        attachScreenshot(named: "after-outside-kill-switch")
        XCTAssertTrue(ended.exists, "the app didn't show the killed session ended")
        XCTAssertFalse(showedOther, "the app showed the session tmux moved its client to")
        XCTAssertFalse(app.buttons["terminal.navigation.title"].label.contains("moved-here"),
                       "the other session's window is on screen")
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-latency-switch-<uuid>` session and waits for its terminal.
    private func startLiveSession(fields: [String: String]) throws -> (LiveSSHConfiguration, String) {
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-latency-switch-\(UUID().uuidString.lowercased().prefix(8))"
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
        app.launchArguments += LiveSSHLaunch.skipsFirstRun
        app.launch()

        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return (ssh, session)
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
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed").allElementsBoundByIndex
            .map { $0.label }
        guard shown.contains(expected) else {
            XCTFail("Refusing to trust a host key other than the expected fingerprint.")
            return false
        }
        let trust = app.buttons["terminal.status.hostKey.updateTrust"].exists
            ? app.buttons["terminal.status.hostKey.updateTrust"]
            : app.buttons["Trust Server"]
        guard trust.waitForExistence(timeout: 2) else { return false }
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

    private func typeIntoTerminal(_ command: String) {
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        }
        // A leading space keeps the command out of the shell's history.
        app.typeText(" \(command)\n")
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
