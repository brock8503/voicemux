import XCTest

/// Exploration probe, run by hand with live-gate.sh --here (skipped elsewhere). Drives agent tools through their real
/// handlers against the live gate's tmux server, with a scripted agent (one tool call per "qNN" message), and prints
/// each step's time and its own tool cards as "EXPLORE" lines. It prints card labels, never reply text. Its tests
/// aren't named testLive, so a train's live gate, which runs a changed file's testLive functions, never picks them.
final class AgentToolsLiveExploreUITests: AgentUITestCase {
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
    private var script = "live-explore-tools"
    private var fixedSession: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard harness.runDirectory != nil, harness.fieldsIfEnabled() != nil else {
            throw XCTSkip("Run through live-gate.sh, which supplies the live SSH host and cleanup harness.")
        }
        try harness.waitForEarlierCleanupThenMarkThisTest()
    }

    override func tearDown() {
        app.terminate()
        super.tearDown()
    }

    /// Session a starts attached; q01 makes session b on the same server, q06 opens it in the app, and the rest
    /// switch, type, kill and switch back between them.
    func testExploreAgentTwoSessions() throws {
        fixedSession = "voicemux-agent-live-explore-a"
        try recordSession("voicemux-agent-live-explore-b")
        try explore(script: "live-explore-two", steps: 22, settle: [1: 2, 6: 3, 13: 2, 17: 3, 21: 2])
    }

    func testExploreAgentRename() throws {
        try explore(script: "live-explore-rename", steps: 10, settle: [2: 4, 6: 2, 7: 1, 8: 3])
    }

    func testExploreAgentTools() throws {
        try explore(
            script: "live-explore-tools", steps: 58,
            settle: [7: 5, 15: 2, 19: 3, 24: 2, 29: 3, 42: 3, 55: 2, 56: 3, 57: 4]
        )
    }

    private func explore(script: String, steps: Int, settle: [Int: TimeInterval]) throws {
        self.script = script
        let session = try startLiveSession()
        try recordSession(session + "-r")
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        if dock.waitForExistence(timeout: 5) { dock.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["agent.drawer"].firstMatch.waitForExistence(timeout: 10))

        for step in 1...steps {
            let id = String(format: "q%02d", step)
            send(id)
            let started = Date()
            var finished = false
            var approved = false
            while Date().timeIntervalSince(started) < 60 {
                if stepFinished(id) { finished = true; break }
                let runs = NSPredicate(format: "identifier BEGINSWITH 'agent.approval.' AND identifier ENDSWITH '.run'")
                let run = app.buttons.matching(runs).firstMatch
                if !approved, run.exists { run.tap(); approved = true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            let wall = Int(Date().timeIntervalSince(started) * 1000)
            print("EXPLORE \(id) wall=\(wall)ms approved=\(approved) finished=\(finished)")
            if let pause = settle[step] { RunLoop.current.run(until: Date().addingTimeInterval(pause)) }
            for card in cardLines(id) { print("EXPLORE card(\(id)) \(card)") }
            if script != "live-explore-tools" || [8, 19, 21, 29, 42, 56, 58].contains(step) {
                let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                shot.name = "after-\(id)"
                shot.lifetime = .keepAlways
                add(shot)
            }
        }
        let all = XCTAttachment(string: transportLog().joined(separator: "\n"))
        all.name = "transport-log"
        all.lifetime = .keepAlways
        add(all)
    }

    /// The step's ids: its own call and the second call a step may make ("q55b").
    private func callIDs(_ id: String) -> [String] { [id, id + "b"] }

    /// A step is finished once the agent's "done qNN" line shows, its own call's card has ended, and none of its
    /// cards is still running, connecting or waiting for approval. The script says "done qNN" as soon as it makes
    /// the call, so a call waiting on its approval card has no tool card yet and must not count as finished.
    private func stepFinished(_ id: String) -> Bool {
        let said = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "done \(id)")).firstMatch
        guard said.exists, callEnded(id) else { return false }
        return callIDs(id).allSatisfy { call in
            let status = app.descendants(matching: .any)["agent.tool.\(call).status"].firstMatch
            return !status.exists || callEnded(call)
        }
    }

    /// Whether the call's tool card shows an end status, with no approval card left for it.
    private func callEnded(_ call: String) -> Bool {
        guard !app.descendants(matching: .any)["agent.approval.\(call)"].firstMatch.exists else { return false }
        let status = app.descendants(matching: .any)["agent.tool.\(call).status"].firstMatch
        return status.exists && ["done", "failed", "denied"].contains(status.label)
    }

    /// The step's own card parts, read by identifier so cards added or dropped meanwhile cannot shift the read.
    private func cardLines(_ id: String) -> [String] {
        callIDs(id).flatMap { call in
            ["status", "summary", "failure"].compactMap { part -> String? in
                let key = "agent.tool.\(call).\(part)"
                // The summary's identifier lands on a container whose own label is empty; its text is a child.
                let text = app.staticTexts[key].firstMatch
                let element = text.exists ? text : app.descendants(matching: .any)[key].firstMatch
                guard element.exists else { return nil }
                let child = element.staticTexts.firstMatch
                let label = element.label.isEmpty && child.exists ? child.label : element.label
                return "\(call).\(part)=\(label.isEmpty ? element.value as? String ?? "" : label)"
            }
        }
    }

    /// Sends `text` from the drawer's composer, reopening the drawer from the dock if a tool closed it.
    private func send(_ text: String) {
        let field = app.textViews["agent.composer.field"]
        if !field.waitForExistence(timeout: 3) {
            let dock = app.buttons["agent.dock"]
            if dock.waitForExistence(timeout: 3) { dock.tap() }
            _ = field.waitForExistence(timeout: 5)
        }
        triggerScriptedText(text)
    }

    // MARK: Live SSH (as AgentLiveE2ETests)

    private func startLiveSession() throws -> String {
        let fields = try XCTUnwrap(harness.fieldsIfEnabled())
        let path = try XCTUnwrap(fields["config"])
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let ssh = try JSONDecoder().decode(LiveSSHConfiguration.self, from: data)
        let session = fixedSession ?? "voicemux-agent-live-\(UUID().uuidString.lowercased())"
        try recordSession(session)
        app.launchArguments += ["-\(Self.checkInKey)", "NO"]
        app.launchEnvironment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = script
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_TYPE_FREELY"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SEED_CONNECTION"] = "1"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_NAME"] = ssh.displayName ?? "Live SSH"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = ssh.host
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_PORT"] = ssh.port ?? "22"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_USERNAME"] = ssh.username
        if let tmux = ssh.tmuxExecutablePath { app.launchEnvironment["VOICEMUX_DEBUG_TMUX_EXECUTABLE_PATH"] = tmux }
        app.launchEnvironment["VOICEMUX_DEBUG_CREDENTIALS_FILE"] = path
        app.launchEnvironment["VOICEMUX_DEBUG_TMUX_SESSION"] = session
        app.launchEnvironment["VOICEMUX_DEBUG_EPHEMERAL_STORAGE"] = "1"
        app.launchArguments += LiveSSHLaunch.skipsFirstRun
        app.launch()
        let saved = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "the seeded session is missing")
        saved.tap()
        waitForTerminal(timeout: 60, expectedHostKey: fields["expectedHostKey"])
        return session
    }

    private func waitForTerminal(timeout: TimeInterval, expectedHostKey: String?) {
        let deadline = Date().addingTimeInterval(timeout)
        let failed = app.staticTexts.matching(identifier: "terminal.status.failed")
        while Date() < deadline {
            if app.descendants(matching: .any)["terminal.input.ready"].firstMatch.exists { return }
            if failed.firstMatch.exists {
                if trustHostKey(expectedHostKey) || restart() {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                    continue
                }
                XCTFail(failed.allElementsBoundByIndex.map { $0.label }.joined(separator: " / "))
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("Timed out waiting for the live terminal.")
    }

    private func trustHostKey(_ expected: String?) -> Bool {
        guard app.staticTexts["Check this server’s key"].exists else { return false }
        guard let expected, !acceptedHostKey else { return acceptedHostKey }
        let shown = app.staticTexts.matching(identifier: "terminal.status.failed")
            .allElementsBoundByIndex.map { $0.label }
        guard shown.contains(expected) else { return false }
        let trust = app.buttons["terminal.status.hostKey.updateTrust"].exists
            ? app.buttons["terminal.status.hostKey.updateTrust"] : app.buttons["Trust Server"]
        guard trust.waitForExistence(timeout: 2) else { return false }
        trust.tap()
        acceptedHostKey = true
        return true
    }

    private func restart() -> Bool {
        guard !restarted, app.staticTexts["Session Ended"].exists, app.buttons["Restart"].exists else { return false }
        app.buttons["Restart"].tap()
        restarted = true
        return true
    }

    private func recordSession(_ session: String) throws {
        guard session.range(of: #"^voicemux-agent-live-[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              let path = harness.recordPath("sessions") else {
            throw LiveSSHHarness.Error(description: "Cannot record the live tmux session for cleanup.")
        }
        try harness.append("\(session)\n", to: path)
    }
}
