import Foundation
import XCTest

/// Opt-in live test: another tmux client renames the session the app has open, then tmux ends the app's client, and
/// the app reconnects to the session under its new name. It runs through
/// `scripts/voicemux_live_ui_test_with_cleanup.sh` and skips without it.
///
/// The rename is typed into the pane's shell, so it comes from a tmux client other than the app's control client, as
/// a laptop's would. Both names are recorded in the harness's cleanup manifest.
final class TmuxOutsideRenameLiveUITests: VoiceMuxUITestCase {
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

    func testLiveAnOutsideRenameIsFollowedThroughAReconnect() throws {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let (ssh, session) = try startLiveSession(fields: fields)
        let renamed = "\(session)-moved"
        try recordSession(renamed)
        let tmux = ssh.tmuxExecutablePath ?? "tmux"

        typeIntoTerminal("\(tmux) rename-session -t '=\(session)' '\(renamed)'; \(tmux) detach-client -s '=\(renamed)'")

        // tmux ends the app's client; the app reconnects, by name, to the session it had open.
        try expectTheReconnectFollows(renamed, screenshot: "after-outside-rename-reconnect")
    }

    /// The rename happens while the link is down: the sshd process that serves the app's control client (its parent,
    /// as the launch script execs tmux) is stopped, so tmux's word of the rename never leaves the server, and then
    /// killed, which drops the connection. tmux writes a control client's output itself, so stopping the client would
    /// not hold it back. The reconnect finds no session by the old name and must find the same session by its id.
    func testLiveARenameWhileTheLinkIsDownIsFollowedThroughAReconnect() throws {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let (ssh, session) = try startLiveSession(fields: fields)
        let renamed = "\(session)-moved"
        try recordSession(renamed)
        let tmux = ssh.tmuxExecutablePath ?? "tmux"
        let clients = "\(tmux) list-clients -F '#{client_control_mode} #{client_pid}'"
        let controlClient = "$(\(clients) | awk '$1 == 1 {print $2}')"

        typeIntoTerminal(
            "P=$(ps -o ppid= -p \(controlClient) | tr -d ' '); kill -STOP $P; "
                + "\(tmux) rename-session -t '=\(session)' '\(renamed)'; kill -KILL $P"
        )

        try expectTheReconnectFollows(renamed, screenshot: "after-rename-while-down-reconnect")
    }

    /// The app reconnects to the session under `renamed`: the title takes it and the terminal comes back.
    private func expectTheReconnectFollows(_ renamed: String, screenshot: String) throws {
        let title = app.buttons["terminal.navigation.title.session"]
        let followed = NSPredicate(format: "label == %@", renamed)
        let deadline = Date().addingTimeInterval(45)
        while Date() < deadline {
            XCTAssertFalse(app.staticTexts["Session Ended"].exists, "the reconnect lost the renamed session")
            if app.staticTexts["Session Ended"].exists { break }
            if title.exists, followed.evaluate(with: title),
               app.descendants(matching: .any)["terminal.input.ready"].exists { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        attachScreenshot(named: screenshot)
        XCTAssertTrue(title.exists && followed.evaluate(with: title), "the title is \(title.label), not the new name")
        XCTAssertTrue(app.descendants(matching: .any)["terminal.input.ready"].exists, "the terminal did not come back")
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-latency-rename-<uuid>` session and waits for its terminal.
    private func startLiveSession(fields: [String: String]) throws -> (LiveSSHConfiguration, String) {
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-latency-rename-\(UUID().uuidString.lowercased().prefix(8))"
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
