import Darwin
import XCTest

/// Opt-in end-to-end tests against a real ElevenLabs agent and a real SSH host. Nothing is scripted or simulated.
/// They run through `scripts/voicemux_live_agent_test.sh`, which hands them the agent configuration file
/// (`VOICEMUX_LIVE_AGENT_CONFIG`) and the SSH cleanup harness, and skip without either.
///
/// The agent is a language model, so the tests assert on the app's own statuses (a tool card reaching done,
/// an approval card appearing, a bubble with text) and never on the agent's wording. The one exception is a
/// marker the test itself put in the pane, which the agent has to read back.
///
/// Each test attaches its own tmux session, `voicemux-agent-live-<uuid>`, recorded in the harness's cleanup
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

    private var harness: LiveSSHHarness { LiveSSHHarness(testName: name) }

    private var agentConfigurationPath = ""
    private var acceptedHostKey = false

    // MARK: Set up

    override func setUpWithError() throws {
        try super.setUpWithError()
        let path = ProcessInfo.processInfo.environment["VOICEMUX_LIVE_AGENT_CONFIG"] ?? ""
        guard !path.isEmpty else {
            throw XCTSkip("Set VOICEMUX_LIVE_AGENT_CONFIG to the live agent's JSON file; run scripts/voicemux_live_agent_test.sh.")
        }
        // A file that is named but unreadable or malformed is a broken run, not an opt-out: the app would
        // have no agent, and the tests could pass or fail for the wrong reason.
        guard let data = FileManager.default.contents(atPath: path), LiveAgentConfigurationFile.parse(data) != nil else {
            XCTFail("VOICEMUX_LIVE_AGENT_CONFIG names \(path), which is unreadable, lacks agent_id, or has a token_endpoint that is not an absolute URL.")
            throw XCTSkip("Invalid live agent configuration.")
        }
        guard harness.runDirectory != nil else {
            throw XCTSkip("Run the live agent tests through scripts/voicemux_live_agent_test.sh, which supplies the live SSH host.")
        }
        agentConfigurationPath = path
        guard harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("The live SSH cleanup harness is not running; run scripts/voicemux_live_agent_test.sh.")
        }
        addUIInterruptionMonitor(withDescription: "Allow the microphone") { alert in
            for title in ["Allow", "OK", "Allow While Using App"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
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
        XCTAssertTrue(waitForAgentReply(containing: nil, timeout: reply), "the agent never answered in text")
    }

    /// The agent reads back a marker the test echoed into the pane. The marker is the one wording check: the
    /// shell computes it, so it appears in the pane's output but not in the typed command line, and only a real
    /// `read_pane` of the output could return it.
    func testLiveReadPane() throws {
        _ = try startLiveSession()
        let marker = "voicemux-live-42"
        typeIntoTerminal("echo voicemux-live-$((6*7))")
        askAgent("read the pane: what did the last command print")

        let card = toolCard("read_pane")
        XCTAssertTrue(card.waitForExistence(timeout: reply), "no read_pane card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "read_pane did not finish: \(toolStatus(of: card).debugDescription)"
        )
        XCTAssertTrue(waitForAgentReply(containing: marker, timeout: reply), "the agent did not repeat the pane's marker")
    }

    /// Asking for a command shows an approval card; Run runs it, and the pane shows its output.
    func testLiveApprovalRoundTrip() throws {
        let session = try startLiveSession()
        askAgent("run `echo approved-$((6*7))`")

        tapApprovalRun(timeout: reply)
        let card = toolCard("run_command")
        XCTAssertTrue(card.waitForExistence(timeout: toolDone), "no run_command card appeared")
        XCTAssertTrue(
            toolStatus(of: card).waitForLabel(containing: "done", timeout: toolDone),
            "run_command did not finish: \(toolStatus(of: card).debugDescription)"
        )
        // The harness captures the pane when the test ends. The shell computes 42, so `approved-42` is in the
        // pane only if the command ran, not when it was merely typed.
        recordPaneExpectation(session: session, marker: "approved-42")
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
        app.launchEnvironment["VOICEMUX_LIVE_AGENT_CONFIG"] = agentConfigurationPath
        app.launchEnvironment["VOICEMUX_LIVE_AGENT_TOKEN_ENDPOINT"] = "http://127.0.0.1:1/token"
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launch()

        // Ephemeral storage opens on Home, where voice starts from the Ask bar's orb.
        let voice = app.buttons["agent.ask-bar.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 10), "the Ask bar voice button is missing")
        voice.tap()
        XCTAssertTrue(element("agent.voice").waitForExistence(timeout: 5), "voice mode did not open")

        let caption = app.staticTexts["agent.voice.caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: reply), "no error was shown")
        let shown = NSPredicate(format: "label != %@", "")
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
    /// How many non-empty agent bubbles there were when the last question was sent; a reply is a new one.
    private var agentBubblesBeforeAsk = 0

    private func askAgent(_ text: String) {
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10), "the conversation did not dock")
        dock.tap()
        XCTAssertTrue(element("agent.drawer").waitForExistence(timeout: 5), "the drawer did not open")
        XCTAssertTrue(
            app.staticTexts["agent.drawer.status"].waitForLabel(containing: "connected", timeout: 30),
            "the agent never connected: \(app.staticTexts["agent.drawer.status"].debugDescription)"
        )
        agentBubblesBeforeAsk = agentBubbles(containing: nil).count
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

    /// The non-empty bubbles the agent wrote (not the user's), those containing `text` when given.
    private func agentBubbles(containing text: String?) -> XCUIElementQuery {
        var format = "identifier BEGINSWITH 'agent.bubble.' AND NOT identifier BEGINSWITH 'agent.bubble.local-user' AND label != ''"
        var arguments: [Any] = []
        if let text {
            format += " AND label CONTAINS %@"
            arguments.append(text)
        }
        return app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: arguments))
    }

    /// Waits for a bubble the agent wrote after the last `askAgent` (a greeting from before it doesn't count),
    /// containing `text` when given, or any text when nil.
    private func waitForAgentReply(containing text: String?, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let bubbles = agentBubbles(containing: text)
            // Any text must be new; a given `text` is one the agent could only have from this question's tools.
            let before = text == nil ? agentBubblesBeforeAsk : 0
            if bubbles.count > before { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private func tapApprovalRun(timeout: TimeInterval) {
        let run = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH 'agent.approval.' AND identifier ENDSWITH '.run'"))
            .firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: timeout), "no approval card appeared")
        run.tap()
    }

    // MARK: Live SSH

    /// Seeds the live server, attaches a new `voicemux-agent-live-<uuid>` session and waits for its terminal.
    private func startLiveSession() throws -> String {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let sshConfigurationPath = try XCTUnwrap(fields["config"], "The cleanup harness marker has no config.")
        let ssh = try JSONDecoder().decode(
            LiveSSHConfiguration.self,
            from: Data(contentsOf: URL(fileURLWithPath: sshConfigurationPath))
        )
        let session = "voicemux-agent-live-\(UUID().uuidString.lowercased())"
        try recordSession(session)

        app.launchEnvironment["VOICEMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = ssh.displayName ?? "Live SSH"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = ssh.host
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_PORT"] = ssh.port ?? "22"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_USERNAME"] = ssh.username
        if let tmux = ssh.tmuxExecutablePath {
            app.launchEnvironment["VOICEMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmux
        }
        app.launchEnvironment["VOICEMUX_DEBUG_HERDR_EXECUTABLE_PATH"] = ssh.herdrExecutablePath ?? "/nonexistent/herdr"
        // XCTest records the launch environment in the result bundle, so the app reads both credentials
        // from their files itself; only the paths are passed.
        app.launchEnvironment["VOICEMUX_DEBUG_CREDENTIALS_FILE"] = sshConfigurationPath
        app.launchEnvironment["VOICEMUX_LIVE_AGENT_CONFIG"] = agentConfigurationPath
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = session
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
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

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-agent-live-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(description: "Cannot record the live tmux session for cleanup; refusing to create it.")
        }
        try harness.append("\(session)\n", to: path)
    }

    /// Asks the harness to capture the session's first pane, history included, when the test ends and fail the
    /// run unless it contains `marker`.
    private func recordPaneExpectation(session: String, marker: String) {
        XCTAssertNotNil(marker.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression), "unsafe marker")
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
}
