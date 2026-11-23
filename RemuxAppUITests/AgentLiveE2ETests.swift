import Darwin
import XCTest

/// Opt-in end-to-end tests against a real ElevenLabs agent and a real SSH host. Nothing is scripted or simulated.
/// They run through `scripts/remux_live_agent_test.sh`, which hands them the agent configuration file
/// (`REMUX_LIVE_AGENT_CONFIG`) and the SSH cleanup harness, and skip without either.
///
/// The agent is a language model, so the tests assert on the app's own statuses (a tool card reaching done,
/// an approval card appearing, a bubble with text) and never on the agent's wording. The one exception is a
/// marker the test itself put in the pane, which the agent has to read back.
///
/// Each test attaches its own tmux session, `remux-agent-live-<uuid>`, recorded in the harness's cleanup
/// manifest so the harness removes it. What the agent typed or ran is checked by the harness, which
/// captures the pane over its own SSH connection when the test ends.
final class AgentLiveE2ETests: AgentUITestCase {
    /// A reply from the model, which can take a while, with a tool call and the app-control hop in it.
    private let reply: TimeInterval = 30
    private let toolDone: TimeInterval = 20

    private struct LiveSSHConfiguration: Decodable {
        var displayName: String?
        let host: String
        var port: String?
        let username: String
        var tmuxExecutablePath: String?
        var herdrExecutablePath: String?
    }

    private struct HarnessError: Error, CustomStringConvertible {
        let description: String
    }

    private var agentConfigurationPath = ""
    private var runDirectory: URL?
    private var acceptedHostKey = false

    // MARK: Set up

    override func setUpWithError() throws {
        try super.setUpWithError()
        let path = ProcessInfo.processInfo.environment["REMUX_LIVE_AGENT_CONFIG"] ?? ""
        guard !path.isEmpty, FileManager.default.isReadableFile(atPath: path) else {
            throw XCTSkip("Set REMUX_LIVE_AGENT_CONFIG to the live agent's JSON file; run scripts/remux_live_agent_test.sh.")
        }
        guard let run = ProcessInfo.processInfo.environment["REMUX_LIVE_RUN_DIR"], !run.isEmpty else {
            throw XCTSkip("Run the live agent tests through scripts/remux_live_agent_test.sh, which supplies the live SSH host.")
        }
        agentConfigurationPath = path
        runDirectory = URL(fileURLWithPath: run, isDirectory: true)
        guard harnessFields() != nil else {
            throw XCTSkip("The live SSH cleanup harness is not running; run scripts/remux_live_agent_test.sh.")
        }
        addUIInterruptionMonitor(withDescription: "Allow the microphone") { alert in
            for title in ["Allow", "OK", "Allow While Using App"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        try waitForEarlierTestCleanupThenMarkThisTest()
    }

    override func tearDown() {
        // The harness removes this test's tmux sessions as soon as it ends; a running app would reattach.
        app.terminate()
        super.tearDown()
    }

    // MARK: Tests

    /// "list my servers" makes the agent call `list_servers`, which finishes, and answer in words.
    func testLiveListServersByText() throws {
        _ = try startLiveSession()
        askAgent("list my servers")

        let card = toolCard("list_servers")
        XCTAssertTrue(card.waitForExistence(timeout: reply), "no list_servers card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "list_servers did not finish: \(toolStatus(of: card).debugDescription)"
        )
        XCTAssertTrue(waitForAgentText(containing: nil, timeout: reply), "the agent never answered in text")
    }

    /// The agent reads back a marker the test echoed into the pane. The marker is the one wording check: it is a
    /// literal only a real `read_pane` could return.
    func testLiveReadPane() throws {
        _ = try startLiveSession()
        let marker = "remux-live-marker"
        typeIntoTerminal("echo \(marker)")
        askAgent("what does the last line of the pane say")

        let card = toolCard("read_pane")
        XCTAssertTrue(card.waitForExistence(timeout: reply), "no read_pane card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "read_pane did not finish: \(toolStatus(of: card).debugDescription)"
        )
        XCTAssertTrue(waitForAgentText(containing: marker, timeout: reply), "the agent did not repeat the pane's marker")
    }

    /// Asking for a command shows an approval card; Run runs it, and the pane shows its output.
    func testLiveApprovalRoundTrip() throws {
        let session = try startLiveSession()
        askAgent("run `echo approved-marker`")

        tapApprovalRun(timeout: reply)
        let card = toolCard("run_command")
        XCTAssertTrue(card.waitForExistence(timeout: toolDone), "no run_command card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "run_command did not finish: \(toolStatus(of: card).debugDescription)"
        )
        // The harness captures the pane when the test ends.
        recordPaneExpectation(session: session, marker: "approved-marker")
    }

    /// Smoke check: text the agent types with its `type_text` tool reaches the pane.
    func testLiveTypeTextEchoesInPane() throws {
        let session = try startLiveSession()
        let marker = "typed" + UUID().uuidString.prefix(8).lowercased()
        askAgent("type the text \(marker) at the prompt without pressing enter")

        tapApprovalRun(timeout: reply)
        let card = toolCard("type_text")
        XCTAssertTrue(card.waitForExistence(timeout: toolDone), "no type_text card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "type_text did not finish: \(toolStatus(of: card).debugDescription)"
        )
        recordPaneExpectation(session: session, marker: marker)
    }

    /// Smoke check: a token endpoint that refuses the connection ends voice mode with a message the user can
    /// read, not a silent orb. Only that a message is shown is asserted, never what it says.
    func testLiveVoiceTokenFailureShowsReadableError() throws {
        app.launchEnvironment["REMUX_LIVE_AGENT_CONFIG"] = agentConfigurationPath
        app.launchEnvironment["REMUX_LIVE_AGENT_TOKEN_ENDPOINT"] = "http://127.0.0.1:1/token"
        app.launchEnvironment["REMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launch()

        let launch = app.buttons["agent.launch"]
        XCTAssertTrue(launch.waitForExistence(timeout: 10), "the agent launch button is missing")
        launch.press(forDuration: 0.6)
        XCTAssertTrue(element("agent.voice").waitForExistence(timeout: 5), "voice mode did not open")

        let caption = app.staticTexts["agent.voice.caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: reply), "no error was shown")
        let shown = NSPredicate(format: "label.length > 0")
        XCTAssertEqual(
            XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: caption)], timeout: 5),
            .completed,
            "the error was empty"
        )
    }

    // MARK: Agent helpers

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Opens the drawer, waits until the conversation is live, and sends `text`.
    private func askAgent(_ text: String) {
        app.buttons["agent.launch"].tap()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10), "the conversation did not dock")
        dock.tap()
        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 5), "the drawer did not open")
        XCTAssertTrue(
            app.staticTexts["agent.drawer.status"].waitForLabel(containing: "connected", timeout: 30),
            "the agent never connected: \(app.staticTexts["agent.drawer.status"].debugDescription)"
        )
        triggerScriptedText(text)
    }

    /// The card of the tool named `name`: a tool card's title is the tool's name.
    private func toolCard(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier MATCHES %@", #"^agent\.tool\.[^.]+$"#))
            .containing(NSPredicate(format: "label == %@", name))
            .firstMatch
    }

    private func toolStatus(of card: XCUIElement) -> XCUIElement {
        card.staticTexts.matching(NSPredicate(format: "identifier ENDSWITH %@", ".status")).firstMatch
    }

    /// Waits for a bubble the agent wrote (not the user's) whose text contains `text`, or any text when nil.
    private func waitForAgentText(containing text: String?, timeout: TimeInterval) -> Bool {
        var format = "identifier BEGINSWITH 'agent.bubble.' AND NOT identifier BEGINSWITH 'agent.bubble.local-user'"
        var arguments: [Any] = []
        if let text {
            format += " AND label CONTAINS %@"
            arguments.append(text)
        } else {
            format += " AND label.length > 0"
        }
        let bubble = app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: arguments)).firstMatch
        return bubble.waitForExistence(timeout: timeout)
    }

    private func tapApprovalRun(timeout: TimeInterval) {
        let run = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'agent.approval.' AND identifier ENDSWITH '.run'"))
            .firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: timeout), "no approval card appeared")
        run.tap()
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `remux-agent-live-<uuid>` session and waits for its terminal.
    private func startLiveSession() throws -> String {
        let fields = try XCTUnwrap(harnessFields())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "remux-agent-live-\(UUID().uuidString.lowercased())"
        try recordSession(session)

        app.launchEnvironment["REMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["REMUX_DEBUG_SERVER_NAME"] = ssh.displayName ?? "Live SSH"
        app.launchEnvironment["REMUX_DEBUG_SERVER_HOST"] = ssh.host
        app.launchEnvironment["REMUX_DEBUG_SERVER_PORT"] = ssh.port ?? "22"
        app.launchEnvironment["REMUX_DEBUG_SERVER_USERNAME"] = ssh.username
        if let tmux = ssh.tmuxExecutablePath {
            app.launchEnvironment["REMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmux
        }
        app.launchEnvironment["REMUX_DEBUG_HERDR_EXECUTABLE_PATH"] = ssh.herdrExecutablePath ?? "/nonexistent/herdr"
        // XCTest records the launch environment in the result bundle, so the app reads both credentials
        // from their files itself; only the paths are passed.
        app.launchEnvironment["REMUX_DEBUG_CREDENTIALS_FILE"] = sshConfigurationPath
        app.launchEnvironment["REMUX_LIVE_AGENT_CONFIG"] = agentConfigurationPath
        app.launchEnvironment["REMUX_DEBUG_TMUX_SESSION"] = session
        app.launchEnvironment["REMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launch()

        let saved = element("library.session.resume")
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminalInput(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return session
    }

    private func waitForTerminalInput(timeout: TimeInterval, expectedHostKey: String?) {
        let deadline = Date().addingTimeInterval(timeout)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        while Date() < deadline {
            if element("terminal.input.ready").exists { return }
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
        guard app.staticTexts["Verify Server"].exists else { return false }
        guard let expected, !acceptedHostKey else { return acceptedHostKey }
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed").allElementsBoundByIndex.map { $0.label }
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

    private var restarted = false

    private func restartEndedSession() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func typeIntoTerminal(_ command: String) {
        waitForLiveTerminalInputReady(timeout: 10)
        if !app.keyboards.firstMatch.exists {
            let keyboard = app.buttons["terminal.keyboard"]
            XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
            keyboard.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        }
        app.typeText(" \(command)\n")
        // Let the echo reach the pane before the agent reads it.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    // MARK: Cleanup harness records

    /// The harness marker's fields, or nil when it is missing, stale (30 minutes) or its process is gone.
    private func harnessFields() -> [String: String]? {
        guard
            let url = runDirectory?.appendingPathComponent("harness.txt"),
            let data = try? Data(contentsOf: url),
            let text = String(data: data, encoding: .utf8)
        else { return nil }
        let fields = text.split(whereSeparator: \.isNewline).reduce(into: [String: String]()) { result, line in
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { result[String(parts[0])] = String(parts[1]) }
        }
        guard
            let pid = fields["pid"].flatMap({ Int32($0) }),
            let startedAt = fields["startedAt"].flatMap({ TimeInterval($0) }),
            Date().timeIntervalSince1970 - startedAt <= 30 * 60,
            pid > 1, Darwin.kill(pid_t(pid), 0) == 0 || errno == EPERM
        else { return nil }
        return fields
    }

    /// XCTest names a test "-[RemuxUITests.AgentLiveE2ETests testLiveExample]".
    private var methodName: String {
        String(name.split(separator: " ").last?.dropLast() ?? "")
    }

    private func recordPath(_ kind: String) -> String? {
        runDirectory?.appendingPathComponent("tests/\(methodName).\(kind)").path
    }

    /// The harness removes `<test>.awaiting-cleanup` once it has checked this test and removed its sessions;
    /// the next test waits for that, so it never sees an earlier test's session.
    private func waitForEarlierTestCleanupThenMarkThisTest() throws {
        guard let records = runDirectory?.appendingPathComponent("tests", isDirectory: true) else { return }
        let suffix = ".awaiting-cleanup"
        let started = Date()
        while true {
            let awaiting = try FileManager.default.contentsOfDirectory(atPath: records.path).filter { $0.hasSuffix(suffix) }
            if awaiting.isEmpty { break }
            for marker in awaiting {
                if let contents = FileManager.default.contents(atPath: records.appendingPathComponent(marker).path), !contents.isEmpty {
                    throw HarnessError(description: "The cleanup harness could not remove the sessions of \(marker.dropLast(suffix.count)).")
                }
            }
            guard Date().timeIntervalSince(started) < 120 else {
                throw HarnessError(description: "The cleanup harness has not finished with \(awaiting.joined(separator: ", ")) after 120 s.")
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        try Data().write(to: records.appendingPathComponent(methodName + suffix))
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^remux-agent-live-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = recordPath("sessions") else {
            throw HarnessError(description: "Cannot record the live tmux session for cleanup; refusing to create it.")
        }
        try append("\(session)\n", to: path)
    }

    /// Asks the harness to capture the session's first pane, history included, when the test ends and fail the
    /// run unless it contains `marker`.
    private func recordPaneExpectation(session: String, marker: String) {
        XCTAssertNotNil(marker.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression), "unsafe marker")
        guard let path = recordPath("expectations") else {
            XCTFail("Live tmux expectations need the cleanup harness's run directory.")
            return
        }
        do {
            try append("pane-index-history-contains\t\(session)\t1\t\(marker)\n", to: path)
        } catch {
            XCTFail("Failed to record the pane expectation: \(error)")
        }
    }

    private func append(_ line: String, to path: String) throws {
        let data = Data(line.utf8)
        if FileManager.default.fileExists(atPath: path) {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }
}
