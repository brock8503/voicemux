import UIKit
import XCTest
@testable import VoiceMux

@MainActor
final class VoiceMuxAppControlTests: XCTestCase {
    private let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
    private let other = SavedServer(displayName: "Mac Mini", host: "mini.example.test", username: "me")

    /// The control holds its model weakly; the test keeps it.
    private var fixtures: [RootModelFixture] = []

    /// The scripted server's pane after a command: what capture-pane returns.
    private nonisolated static let capturedText = "$ ls -la\ntotal 0\n$"
    private nonisolated static let currentCommandQuery = "display-message -p -t %0 '#{pane_current_command}'"

    /// The scripted server: real window index 1, the pane at a zsh prompt showing `capturedText`.
    private nonisolated static func reply(_ line: String) -> ScriptedTmuxServerTransport.Reply {
        if line.hasPrefix("list-windows -F '#{window_id} #{window_index}'") { return .body("@0 1") }
        if line.hasPrefix("capture-pane") { return .body(capturedText) }
        if line == currentCommandQuery { return .body("zsh") }
        if line.hasPrefix("kill-session") { return .exit }
        return .body("")
    }

    /// Polls every 20 ms; a shell with the same output at two polls in a row is quiet enough.
    private static let fastWaiting = VoiceMuxAppControl.Waiting(
        pollInterval: .milliseconds(20), limit: .seconds(5), surfaceWait: .seconds(5), quietPeriod: .milliseconds(20)
    )

    /// The scripted server with `program` answering the foreground-program polls and `captures` the
    /// captures, the first of them the one taken just before Enter.
    private static func server(
        program: @escaping @Sendable () -> String,
        captures: @escaping @Sendable () -> String
    ) -> ScriptedTmuxServerTransport {
        ScriptedTmuxServerTransport { line in
            if line == currentCommandQuery { return .body(program()) }
            if line.hasPrefix("capture-pane") { return .body(captures()) }
            return reply(line)
        }
    }

    /// `transports` serve the tmux sessions they're named for; any other gets the default server.
    private func makeControl(
        servers: [SavedServer]? = nil,
        transport: ScriptedTmuxServerTransport? = nil,
        transports: [String: ScriptedTmuxServerTransport] = [:],
        tmuxSessions: [String] = ["main", "logs"],
        waiting: VoiceMuxAppControl.Waiting = VoiceMuxAppControlTests.fastWaiting
    ) async throws -> (RootModelFixture, VoiceMuxAppControl) {
        let servers = servers ?? [server]
        var transports = transports
        if let transport { transports["main"] = transport }
        let fixture = makeRootModelFixture(
            servers: servers,
            tmuxTransport: { [transports] name in
                transports[name] ?? ScriptedTmuxServerTransport(sessionName: name, respond: VoiceMuxAppControlTests.reply)
            },
            tmuxSessions: tmuxSessions
        )
        for server in servers { try await fixture.savePassword("demo-password", server.id) }
        await fixture.model.load()
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(model: fixture.model, waiting: waiting, loadShortcuts: { [] })
        return (fixture, control)
    }

    private func terminalState(_ control: VoiceMuxAppControl, file: StaticString = #filePath, line: UInt = #line) throws -> AgentTerminalState {
        guard case .terminal(let state) = control.screen else {
            XCTFail("expected a terminal, got \(control.screen)", file: file, line: line)
            throw CancellationError()
        }
        return state
    }

    // MARK: Servers and sessions

    func testServersComeFromLibrary() async throws {
        let (_, control) = try await makeControl(servers: [server, other])

        let servers = control.servers()

        XCTAssertEqual(servers.map(\.name), ["Build Host", "Mac Mini"])
        XCTAssertEqual(servers.map(\.host), ["build.example.test", "mini.example.test"])
    }

    func testServersAreEmptyWithAnEmptyLibrary() async throws {
        let (_, control) = try await makeControl(servers: [])

        XCTAssertEqual(control.servers(), [])
    }

    /// The agent lists a server's sessions while a pull to refresh lists them too: the two share the one
    /// discovery, and both get its sessions.
    func testAgentListSessionsDuringPullToRefresh() async throws {
        let discoveries = DiscoveryCounter()
        let fixture = makeRootModelFixture(
            servers: [server],
            tmuxSessions: ["main", "logs"],
            onTmuxDiscovery: {
                await discoveries.begin()
                try? await Task.sleep(for: .milliseconds(200))
            }
        )
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(model: fixture.model, waiting: Self.fastWaiting, loadShortcuts: { [] })
        // The launch's own discovery first.
        await fixture.model.refreshSessionsAndWait(for: server.id)
        let before = await discoveries.count

        let pull = Task { @MainActor in await fixture.model.refreshSessionsAndWait(for: self.server.id) }
        while await discoveries.count == before { await Task.yield() }
        async let listed = control.sessions(onServer: "Build Host")
        let secondPull = Task { @MainActor in await fixture.model.refreshSessionsAndWait(for: self.server.id) }
        let sessions = try await listed
        await pull.value
        await secondPull.value

        XCTAssertEqual(sessions.map(\.name), ["main", "logs"])
        let after = await discoveries.count
        XCTAssertEqual(after - before, 1, "the refreshes and the agent's listing each ran a discovery")
    }

    // MARK: Opening a session that needs the connection setup

    /// A control over a server whose session `main` discovery listed before its password went missing,
    /// so opening it brings up the connection setup. `clock` moves the control's time on.
    /// With `saved` false, `main` is only discovered, not saved.
    /// With `answers` false, the session's tmux never answers, as a terminal stuck signing in.
    private func makeControlNeedingPassword(
        clock: TestClock, saved: Bool = true, answers: Bool = true
    ) async throws -> (RootModelFixture, VoiceMuxAppControl) {
        let main = SavedWorkspace(serverID: server.id, sessionName: "main")
        let fixture = makeRootModelFixture(
            servers: [server],
            workspaces: saved ? [main] : [],
            tmuxTransport: { name in
                answers
                    ? ScriptedTmuxServerTransport(sessionName: name, respond: VoiceMuxAppControlTests.reply)
                    : DeterministicTmuxControlTransport(chunks: []) as any TmuxControlTransport
            },
            tmuxSessions: ["main"]
        )
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        await fixture.model.refreshSessionsAndWait(for: server.id)
        try await fixture.deletePassword(server.id)
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(
            model: fixture.model, waiting: Self.fastWaiting, loadShortcuts: { [] }, now: { clock.now }
        )
        return (fixture, control)
    }

    private func waitForSetup(_ model: VoiceMuxRootModel) async {
        for _ in 0..<400 where model.connectionSetup == nil { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(model.connectionSetup, "the connection setup didn't come up")
    }

    func testOpenSessionWaitsForTheConnectionSetupThenSucceeds() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock)

        let open = Task { @MainActor in try await control.openSession(server: "Build Host", session: "main") }
        await waitForSetup(fixture.model)
        // Past open_session's usual wait: the setup is still the user's to finish.
        clock.advance(by: .seconds(30))
        try await Task.sleep(for: .milliseconds(150))
        fixture.model.updateDraft { $0.password = "new-password" }
        await fixture.model.saveAndConnect()

        let opened = try await open.value
        XCTAssertTrue(opened)
        XCTAssertEqual(try terminalState(control).session, "main")
    }

    func testOpenSessionOfADiscoveredOnlySessionWaitsForTheConnectionSetupThenSucceeds() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock, saved: false)

        let open = Task { @MainActor in try await control.openSession(server: "Build Host", session: "main") }
        await waitForSetup(fixture.model)
        fixture.model.updateDraft { $0.password = "new-password" }
        await fixture.model.saveAndConnect()

        let opened = try await open.value
        XCTAssertTrue(opened)
        XCTAssertEqual(try terminalState(control).session, "main")
    }

    func testOpenSessionOfADiscoveredOnlySessionFailsWhenTheConnectionSetupIsClosed() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock, saved: false)

        let open = Task { @MainActor in try await control.openSession(server: "Build Host", session: "main") }
        await waitForSetup(fixture.model)
        fixture.model.cancelSetup()

        do {
            _ = try await open.value
            XCTFail("open_session succeeded after the setup was closed")
        } catch let error as AgentControlError {
            XCTAssertEqual(error, VoiceMuxAppControl.setupClosed)
        }
    }

    func testOpenSessionFailsWhenTheConnectionSetupIsClosed() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock)

        let open = Task { @MainActor in try await control.openSession(server: "Build Host", session: "main") }
        await waitForSetup(fixture.model)
        fixture.model.cancelSetup()

        do {
            _ = try await open.value
            XCTFail("open_session succeeded after the setup was closed")
        } catch let error as AgentControlError {
            XCTAssertEqual(error, VoiceMuxAppControl.setupClosed)
        }
    }

    /// Once the setup closes with the session connecting, the session gets open_session's usual wait to
    /// show, from then, not what is left of the setup's: a terminal stuck signing in answers in seconds.
    func testOpenSessionWaitsTheUsualTimeOnceTheConnectionSetupHasClosed() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock, answers: false)

        var result: Bool?
        let open = Task { @MainActor in
            let opened = try await control.openSession(server: "Build Host", session: "main")
            result = opened
            return opened
        }
        await waitForSetup(fixture.model)
        clock.advance(by: .seconds(30))
        try await Task.sleep(for: .milliseconds(150))
        fixture.model.updateDraft { $0.password = "new-password" }
        await fixture.model.saveAndConnect()
        XCTAssertNil(fixture.model.connectionSetup)
        XCTAssertFalse(fixture.model.activeSessions.isEmpty)
        // Lets open_session see the setup closed before the time moves on.
        try await Task.sleep(for: .milliseconds(150))

        // Under the usual wait since the setup closed: still waiting, though the start was longer ago.
        clock.advance(by: .seconds(9))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(result, "open_session answered before the usual wait ran out")

        clock.advance(by: .seconds(2))
        for _ in 0..<200 where result == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(result, false, "open_session kept the setup's wait after the setup closed")
        open.cancel()
    }

    func testOpenSessionGivesUpOnTheConnectionSetupAfterItsWait() async throws {
        let clock = TestClock()
        let (fixture, control) = try await makeControlNeedingPassword(clock: clock)

        let open = Task { @MainActor in try await control.openSession(server: "Build Host", session: "main") }
        await waitForSetup(fixture.model)
        clock.advance(by: .seconds(111))

        do {
            _ = try await open.value
            XCTFail("open_session kept waiting past its limit")
        } catch let error as AgentControlError {
            XCTAssertEqual(error, VoiceMuxAppControl.setupTimedOut)
        }
        XCTAssertNotNil(fixture.model.connectionSetup, "the setup stays for the user")
    }

    func testSessionsListDiscoveredSessionsOnTheNamedServer() async throws {
        let (_, control) = try await makeControl()

        let sessions = try await control.sessions(onServer: "BUILD HOST")

        XCTAssertEqual(sessions, [
            AgentSessionSummary(name: "main", backend: "tmux", attached: false),
            AgentSessionSummary(name: "logs", backend: "tmux", attached: false),
        ])
    }

    func testOpenSessionMatchesServerByDisplayNameCaseInsensitive() async throws {
        let (_, control) = try await makeControl()

        try await control.openSession(server: "build host", session: "main")

        let state = try terminalState(control)
        XCTAssertEqual(state.server, "Build Host")
        XCTAssertEqual(state.session, "main")
        XCTAssertEqual(state.backend, .tmux)
        XCTAssertEqual(state.windows, [AgentWindowSummary(id: "@0", index: 1, name: "window-0", active: true)])
        XCTAssertEqual(state.focusedWindow, "@0")
        XCTAssertEqual(state.focusedPane, "%0")
    }

    func testPaneSummariesCarryForegroundCommandAndPath() async throws {
        let (_, control) = try await makeControl()

        try await control.openSession(server: "Build Host", session: "main")

        XCTAssertEqual(try terminalState(control).panes, [
            AgentPaneSummary(id: "%0", window: "@0", command: "zsh", path: "/home/demo", active: true),
        ])
    }

    func testOpenUnknownServerThrowsNotFoundWithHint() async throws {
        let (_, control) = try await makeControl(servers: [server, other])

        do {
            try await control.openSession(server: "nas", session: "main")
            XCTFail("expected notFound")
        } catch let error as AgentControlError {
            XCTAssertEqual(error, .notFound(kind: "server", name: "nas", hint: "Saved servers: Build Host, Mac Mini."))
        }
    }

    func testOpenUnknownSessionThrowsNotFoundListingSessions() async throws {
        let (_, control) = try await makeControl()

        do {
            try await control.openSession(server: "Build Host", session: "nope")
            XCTFail("expected notFound")
        } catch let error as AgentControlError {
            XCTAssertEqual(error, .notFound(kind: "session", name: "nope", hint: "Sessions on Build Host: main, logs."))
        }
    }

    func testGoHomeShowsLibrary() async throws {
        let (_, control) = try await makeControl()
        try await control.openSession(server: "Build Host", session: "main")

        await control.goHome()

        XCTAssertEqual(control.screen, .home)
    }

    // MARK: Windows

    func testWindowResolvesByIndexOrName() async throws {
        let (_, control) = try await makeControl()
        try await control.openSession(server: "Build Host", session: "main")

        // window-0 is tmux's window 1: the real index names it, its position doesn't.
        for argument in ["1", "@0", "window-0", "WINDOW-0", "win"] {
            XCTAssertNoThrow(try control.focusWindow(argument), argument)
        }
        XCTAssertThrowsError(try control.focusWindow("0")) { error in
            XCTAssertEqual(error as? AgentControlError, .notFound(kind: "window", name: "0", hint: "Windows: 1 window-0 (@0)."))
        }
    }

    func testWindowResolutionPrefersRealIndexThenExactNameThenUniquePrefix() throws {
        let windows = [
            AgentWindowSummary(id: "@1", index: 0, name: "build", active: true),
            AgentWindowSummary(id: "@2", index: 2, name: "builder", active: false),
            AgentWindowSummary(id: "@3", index: 3, name: "2", active: false),
        ]

        XCTAssertEqual(try VoiceMuxAppControl.resolveWindow("2", in: windows).id, "@2")
        XCTAssertEqual(try VoiceMuxAppControl.resolveWindow("@3", in: windows).id, "@3")
        XCTAssertEqual(try VoiceMuxAppControl.resolveWindow("BUILD", in: windows).id, "@1")
        XCTAssertEqual(try VoiceMuxAppControl.resolveWindow("builde", in: windows).id, "@2")
        XCTAssertThrowsError(try VoiceMuxAppControl.resolveWindow("bui", in: windows)) { error in
            XCTAssertEqual(error as? AgentControlError, .notFound(
                kind: "window", name: "bui",
                hint: "More than one window matches: 0 build (@1), 2 builder (@2). Use the window's index or id."
            ))
        }
    }

    func testWindowIndexIsNilWhenTmuxCanNotListWindows() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line.hasPrefix("list-windows -F") ? .error("no server") : .body("")
        }
        let (_, control) = try await makeControl(transport: transport)

        try await control.openSession(server: "Build Host", session: "main")

        XCTAssertEqual(try terminalState(control).windows, [AgentWindowSummary(id: "@0", index: nil, name: "window-0", active: true)])
    }

    // MARK: Commands

    func testRunCommandWaitsForCompletionThenCaptures() async throws {
        let transport = Self.server(
            program: { [answers = ScriptedAnswers(["make", "make", "make"], then: "zsh")] in answers.next() },
            captures: { [answers = ScriptedAnswers(["$ ls -la"], then: Self.capturedText)] in answers.next() }
        )
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.count

        let output = try await control.runCommand("ls -la", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output, AgentPaneText(pane: "%0", text: Self.capturedText, truncated: false, stillRunning: false))
        let sent = await Array(transport.lines.dropFirst(sentBefore))
        let clear = try XCTUnwrap(sent.firstIndex { $0 == "send-keys -H -t %0 05 15" }, "C-e then C-u: \(sent)")
        let paste = try XCTUnwrap(sent.firstIndex { $0.contains("ls -la") }, "\(sent)")
        let snapshot = try XCTUnwrap(sent.firstIndex { $0.hasPrefix("capture-pane") }, "\(sent)")
        let enter = try XCTUnwrap(sent.lastIndex { $0 == "send-keys -H -t %0 0d" }, "\(sent)")
        let polls = sent.indices.filter { sent[$0] == Self.currentCommandQuery }
        let captures = sent.indices.filter { sent[$0].hasPrefix("capture-pane") }
        XCTAssertLessThan(clear, paste, "\(sent)")
        XCTAssertLessThan(paste, snapshot, "\(sent)")
        XCTAssertLessThan(snapshot, enter, "the snapshot is taken just before Enter: \(sent)")
        XCTAssertEqual(polls.count, 5, "make three times, then the shell twice: \(sent)")
        XCTAssertLessThan(enter, polls[0], "\(sent)")
        XCTAssertEqual(captures.count, 3, "the snapshot, then one at each shell reading: \(sent)")
        XCTAssertTrue(sent[snapshot].contains("-t %0 -S -60"), sent[snapshot])
        XCTAssertFalse(sent.contains { $0.hasPrefix("send-keys") && $0.contains(" 1b") }, "no Escape: \(sent)")
    }

    func testRunCommandIsDoneOnlyAfterTwoQuietShellReadingsInARow() async throws {
        let program = ScriptedAnswers(["zsh", "make", "zsh", "zsh"], then: "make")
        let transport = Self.server(program: { program.next() }, captures: { [answers = ScriptedAnswers(["$ a && b"], then: "out\n$")] in answers.next() })
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.count

        let output = try await control.runCommand("a && b", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output.stillRunning, false)
        XCTAssertEqual(output.text, "out\n$")
        let sent = await Array(transport.lines.dropFirst(sentBefore))
        XCTAssertEqual(sent.filter { $0 == Self.currentCommandQuery }.count, 4, "done at the fourth reading, not before: \(sent)")
    }

    func testRunCommandWhoseOutputNeverChangesKeepsWaitingToTheLimit() async throws {
        let transport = Self.server(program: { [answers = ScriptedAnswers([], then: "zsh")] in answers.next() }, captures: { [answers = ScriptedAnswers([], then: "$ sleep 5")] in answers.next() })
        let (fixture, control) = try await makeControl(
            transport: transport,
            waiting: .init(pollInterval: .milliseconds(20), limit: .milliseconds(300), surfaceWait: .seconds(5), quietPeriod: .milliseconds(20))
        )
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        let output = try await control.runCommand("sleep 5", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output.stillRunning, true, "the shell hasn't taken Enter yet")
        XCTAssertEqual(output.note, "The command may still be running. Call read_pane to check.")
    }

    func testRunCommandAtAShellWithChangingOutputIsNotDone() async throws {
        let transport = Self.server(program: { [answers = ScriptedAnswers([], then: "bash")] in answers.next() }, captures: { [answers = ScriptedAnswers.counting(prefix: "line ")] in answers.next() })
        let (fixture, control) = try await makeControl(
            transport: transport,
            waiting: .init(pollInterval: .milliseconds(20), limit: .milliseconds(300), surfaceWait: .seconds(5), quietPeriod: .milliseconds(20))
        )
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        let output = try await control.runCommand("bash build.sh", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output.stillRunning, true, "a script under the shell still printing")
    }

    func testRunCommandThatOutlastsTheLimitSaysItMayStillBeRunning() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line == Self.currentCommandQuery ? .body("make") : Self.reply(line)
        }
        let (fixture, control) = try await makeControl(
            transport: transport,
            waiting: .init(pollInterval: .milliseconds(20), limit: .milliseconds(200), surfaceWait: .seconds(5))
        )
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        let output = try await control.runCommand("make", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output, AgentPaneText(
            pane: "%0", text: Self.capturedText, truncated: false,
            stillRunning: true, note: "The command may still be running. Call read_pane to check."
        ))
        let json = try XCTUnwrap(String(data: JSONEncoder.sorted.encode(output), encoding: .utf8))
        XCTAssertTrue(json.contains(#""still_running":true"#), json)
        let sent = await transport.lines
        XCTAssertTrue(sent.contains { $0.hasPrefix("capture-pane") }, "the pane is read at the limit: \(sent)")
    }

    func testRunCommandKeepsReadingItsOwnPaneWhenTheScreenSwitchesSessions() async throws {
        let program = ScriptedAnswers([], then: "make")
        let main = Self.server(program: { program.next() }, captures: { [answers = ScriptedAnswers(["$ make"], then: "from main")] in answers.next() })
        let logs = ScriptedTmuxServerTransport(sessionName: "logs", respond: Self.reply)
        let (fixture, control) = try await makeControl(transports: ["main": main, "logs": logs])
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        let run = Task { try await control.runCommand("make", pane: nil, budget: .seconds(115)) }
        let polling = await eventually { await main.lines.contains(Self.currentCommandQuery) }
        XCTAssertTrue(polling)
        try await control.openSession(server: "Build Host", session: "logs")
        XCTAssertEqual(try terminalState(control).session, "logs")
        let logsSentBefore = await logs.lines.count
        program.finish(with: "zsh")

        let output = try await run.value

        XCTAssertEqual(output.text, "from main")
        XCTAssertEqual(output.stillRunning, false)
        let logsSent = await Array(logs.lines.dropFirst(logsSentBefore))
        XCTAssertFalse(logsSent.contains { $0.hasPrefix("capture-pane") || $0 == Self.currentCommandQuery }, "\(logsSent)")
    }

    func testRunCommandFailsWhenItsSessionCloses() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line == Self.currentCommandQuery ? .body("make") : Self.reply(line)
        }
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        let run = Task { try await control.runCommand("make", pane: nil, budget: .seconds(115)) }
        let polling = await eventually { await transport.lines.contains(Self.currentCommandQuery) }
        XCTAssertTrue(polling)
        fixture.model.disconnectActiveSession(try XCTUnwrap(fixture.model.activeSessions.first).id)

        do {
            _ = try await run.value
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed("The session closed while the command was running."))
        }
    }

    /// A dropped connection isn't a closed session: tmux keeps running the command, so the agent is told to read
    /// the pane once the session has reconnected rather than that the session closed.
    func testRunCommandWhoseConnectionDropsSaysTheCommandKeepsRunning() async throws {
        let transport = ScriptedTmuxServerTransport { [polls = ScriptedAnswers(["make"], then: "drop")] line in
            guard line == Self.currentCommandQuery else { return Self.reply(line) }
            let answer = polls.next()
            return answer == "drop" ? .drop : .body(answer)
        }
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        do {
            _ = try await control.runCommand("make", pane: nil, budget: .seconds(115))
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed(
                "The connection dropped while the command was running. It keeps running in tmux: "
                    + "read the pane once the session reconnects."
            ))
        }
    }

    func testTypeTextPastesThenPressesEnterInThePane() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.count

        try await control.typeText("yes", submit: true, pane: "%0")

        let sent = await Array(transport.lines.dropFirst(sentBefore))
        let paste = try XCTUnwrap(sent.firstIndex { $0.contains("yes") }, "\(sent)")
        let enter = try XCTUnwrap(sent.firstIndex { $0 == "send-keys -H -t %0 0d" }, "\(sent)")
        XCTAssertLessThan(paste, enter, "\(sent)")
    }

    /// The text went in but Enter didn't, as when the connection drops between them: the text is at the prompt,
    /// which tmux keeps, so the agent is told to send Enter rather than type it all again.
    func testTypeTextWhoseEnterFailsSaysTheTextIsAlreadyTyped() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line == "send-keys -H -t %0 0d" ? .error("not connected") : Self.reply(line)
        }
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }

        do {
            try await control.typeText("yes", submit: true, pane: "%0")
            XCTFail("expected typing to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed(
                "Typed the text into %0, but tmux didn't take Enter, so it waits at the prompt unsent. "
                    + "Send Enter with send_keys rather than typing it again."
            ))
        }
    }

    // MARK: Typing with the terminal off screen

    func testTypingStillWorksWhileTheVoiceScreenCoversTheTerminal() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        fixture.model.agent.presentation = .voice
        pane(of: fixture.model)?.renderer.view.removeFromSuperview()

        try await control.typeText("yes", submit: true, pane: "%0")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains { $0.contains("yes") }, "\(sent)")
    }

    func testTypingStillWorksInTheBackground() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        fixture.model.handleAppLifecyclePhase(.background)

        try await control.typeText("yes", submit: true, pane: "%0")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains { $0.contains("yes") }, "\(sent)")
    }

    func testTypingIntoAPaneThatCanNotDrawWhileTheVoiceScreenCoversItSaysToOpenTheTerminal() async throws {
        let (fixture, control) = try await makeControl()
        try await control.openSession(server: "Build Host", session: "main")
        fixture.model.agent.presentation = .voice

        do {
            try await control.typeText("yes", submit: true, pane: "%0")
            XCTFail("expected typing to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed("Open the terminal to type."))
        }
    }

    func testRunCommandInTheBackgroundFailsFastWhenThePaneCanNotDraw() async throws {
        let (fixture, control) = try await makeControl(
            waiting: .init(pollInterval: .milliseconds(20), limit: .seconds(5), surfaceWait: .seconds(5), quietPeriod: .milliseconds(20))
        )
        try await control.openSession(server: "Build Host", session: "main")
        fixture.model.handleAppLifecyclePhase(.background)
        let started = ContinuousClock.now

        do {
            _ = try await control.runCommand("ls", pane: nil, budget: .seconds(115))
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed("Open the terminal to type."))
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1), "it fails at once rather than waiting for the surface")
    }

    func testRunCommandStillWorksWhileTheVoiceScreenCoversTheTerminal() async throws {
        let transport = Self.server(
            program: { [answers = ScriptedAnswers(["make"], then: "zsh")] in answers.next() },
            captures: { [answers = ScriptedAnswers(["$ ls -la"], then: Self.capturedText)] in answers.next() }
        )
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        fixture.model.agent.presentation = .voice
        pane(of: fixture.model)?.renderer.view.removeFromSuperview()

        let output = try await control.runCommand("ls -la", pane: nil, budget: .seconds(115))

        XCTAssertEqual(output, AgentPaneText(pane: "%0", text: Self.capturedText, truncated: false, stillRunning: false))
    }

    func testRunCommandWhileTheVoiceScreenCoversAPaneThatCanNotDrawFailsFast() async throws {
        let (fixture, control) = try await makeControl(
            waiting: .init(pollInterval: .milliseconds(20), limit: .seconds(5), surfaceWait: .seconds(5), quietPeriod: .milliseconds(20))
        )
        try await control.openSession(server: "Build Host", session: "main")
        fixture.model.agent.presentation = .voice
        let started = ContinuousClock.now

        do {
            _ = try await control.runCommand("ls", pane: nil, budget: .seconds(115))
            XCTFail("expected the run to fail")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed("Open the terminal to type."))
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1), "it fails at once rather than waiting for the surface")
    }

    private func pane(of model: VoiceMuxRootModel) -> TmuxPaneSurface? {
        guard let session = model.activeSessions.first,
              case .tmux(let tmuxModel) = model.terminalRuntime(for: session) else { return nil }
        return tmuxModel.session?.surfacesByPaneID[0]
    }

    func testReadPaneCapturesTheFocusedPane() async throws {
        let (_, control) = try await makeControl()
        try await control.openSession(server: "Build Host", session: "main")

        let text = try await control.readPane(nil, lines: 40)

        XCTAssertEqual(text, AgentPaneText(pane: "%0", text: Self.capturedText, truncated: false))
    }

    func testKillingTheShownSessionByItsIDKillsItByName() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line == "display-message -p '#{session_id}'" ? .body("$42") : Self.reply(line)
        }
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")

        try await control.killSession("$42")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains("kill-session -t '=main'"), "\(sent)")
        XCTAssertTrue(fixture.model.activeSessions.isEmpty)
    }

    func testKillingTheShownSessionInAnotherCaseKillsItByItsName() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")

        try await control.killSession("MAIN")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains("kill-session -t '=main'"), "\(sent)")
        XCTAssertTrue(fixture.model.activeSessions.isEmpty)
    }

    func testKillingASessionWhoseNameDiffersOnlyInCaseKillsThatSessionNotTheShownOne() async throws {
        let transport = ScriptedTmuxServerTransport { line in
            line.hasPrefix("kill-session") ? .body("") : Self.reply(line)
        }
        let (fixture, control) = try await makeControl(transport: transport, tmuxSessions: ["main", "MAIN"])
        try await control.openSession(server: "Build Host", session: "main")

        try await control.killSession("MAIN")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains("kill-session -t '=MAIN'"), "\(sent)")
        XCTAssertFalse(sent.contains("kill-session -t '=main'"), "\(sent)")
        XCTAssertEqual(fixture.model.activeSessions.map(\.target.workspace.sessionName), ["main"], "the shown session stays open")
        XCTAssertEqual(try terminalState(control).session, "main")
    }

    func testKillingTheShownSessionSucceedsWhenTmuxExitsBeforeAnswering() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")

        try await control.killSession("main")

        let sent = await transport.lines
        XCTAssertTrue(sent.contains("kill-session -t '=main'"), "\(sent)")
        XCTAssertTrue(fixture.model.activeSessions.isEmpty)
        XCTAssertEqual(control.screen, .home)
    }

    // MARK: Keys

    func testKeysMapAsShortcutsDo() throws {
        XCTAssertEqual(try VoiceMuxAppControl.input(for: AgentKeyParser.parse("C-c")), .text("\u{03}"))
        XCTAssertEqual(try VoiceMuxAppControl.input(for: AgentKeyParser.parse("M-x")), .text("\u{1B}x"))
        XCTAssertEqual(try VoiceMuxAppControl.input(for: AgentKeyParser.parse("q")), .text("q"))
        XCTAssertEqual(
            try VoiceMuxAppControl.input(for: AgentKeyParser.parse("Enter")),
            .key(GhosttySurfaceKeyEvent(keyCode: .enter))
        )
        XCTAssertEqual(
            try VoiceMuxAppControl.input(for: AgentKeyParser.parse("BTab")),
            .key(GhosttySurfaceKeyEvent(keyCode: .tab, mods: .shift))
        )
        XCTAssertEqual(
            try VoiceMuxAppControl.input(for: AgentKeyParser.parse("C-Up")),
            .key(GhosttySurfaceKeyEvent(keyCode: .arrowUp, mods: .ctrl))
        )
        XCTAssertEqual(
            try VoiceMuxAppControl.input(for: AgentKeyParser.parse("F5")),
            .key(GhosttySurfaceKeyEvent(keyCode: .f5))
        )
    }

    // MARK: Wiring

    func testRootModelRoutesAgentToolCallsAndCancelsApprovalsWhenTheConversationEnds() async throws {
        let (fixture, _) = try await makeControl()
        let model = fixture.model
        await model.agent.launch(mode: .text)
        let wentLive = await agentWaitUntil { model.agent.phase == .live }
        XCTAssertTrue(wentLive, "\(model.agent.phase)")
        let call = AgentToolCall(id: "call-1", name: "update_settings", arguments: Data(#"{"font_size":14}"#.utf8), expectsResponse: true)

        let reply = await model.agent.toolHandler?(call)

        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(model.approvals.pending.map(\.id), ["call-1"])
        await model.agent.end()
        XCTAssertEqual(model.approvals.pending, [])
    }

    func testListServersThroughTheRootModelsRouter() async throws {
        let (fixture, _) = try await makeControl()
        let call = AgentToolCall(id: "call-1", name: "list_servers", arguments: Data("{}".utf8), expectsResponse: true)
        // The router answers only while a conversation is connecting or live; stand in for one.
        let conversation = fixture.model.agent.conversation
        fixture.model.router.currentConversation = { conversation }

        let reply = await fixture.model.router.handle(call)

        guard case .result(let json) = reply else { return XCTFail("expected a result, got \(reply)") }
        XCTAssertTrue(json.contains("Build Host"), json)
    }

    func testWindowIndexesAreReadAgainAfterTheTmuxTool() async throws {
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (_, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let before = await transport.lines.filter { $0.hasPrefix("list-windows -F '#{window_id}") }.count

        _ = try await control.tmux("display-message -p hi")

        XCTAssertEqual(try terminalState(control).windows.first?.index, nil, "the cache was dropped")
        let reread = await eventually {
            await transport.lines.filter { $0.hasPrefix("list-windows -F '#{window_id}") }.count > before
        }
        XCTAssertTrue(reread)
        let indexed = await eventually { (try? self.terminalState(control).windows.first?.index) == 1 }
        XCTAssertTrue(indexed)
    }

    // MARK: Helpers

    private func eventually(timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    // MARK: tmux aliases and settings

    /// The scripted server, with `options` as its `show-options -g` reply.
    private static func server(options: String) -> ScriptedTmuxServerTransport {
        ScriptedTmuxServerTransport { line in
            if line == TmuxConfigMonitor.readCommand { return .body(options) }
            return reply(line)
        }
    }

    private static let buildAlias = #"@voicemux-alias-build "label=Make send=\"make{Enter}\"""#

    func testAgentRunsCurrentServerAliasByName() async throws {
        let transport = Self.server(options: Self.buildAlias)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.aliases["build"] != nil }
        XCTAssertTrue(loaded, "the server's aliases were never read")

        for name in ["build", "Make"] {
            let sentBefore = await transport.lines.count
            try await control.runShortcut(named: name, pane: "%0")
            // The key goes to tmux through the pane's terminal, a moment after the text.
            _ = await eventually { await transport.lines.dropFirst(sentBefore).contains("send-keys -H -t %0 0d") }
            let sent = await Array(transport.lines.dropFirst(sentBefore))
            let text = try XCTUnwrap(sent.firstIndex { $0.contains("make") || $0.contains("6d 61 6b 65") }, "\(sent)")
            let enter = try XCTUnwrap(sent.firstIndex { $0 == "send-keys -H -t %0 0d" }, "\(sent)")
            XCTAssertLessThan(text, enter, "\(name): \(sent)")
        }
    }

    func testAgentCannotRunOtherServersAlias() async throws {
        let (fixture, control) = try await makeControl(
            servers: [server, other],
            transports: ["logs": Self.server(options: #"@voicemux-alias-deploy "label=Ship send=deploy""#)]
        )
        try await control.openSession(server: "Mac Mini", session: "logs")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.other.id]?.aliases["deploy"] != nil }
        XCTAssertTrue(loaded, "the other server's aliases were never read")
        try await control.openSession(server: "Build Host", session: "main")

        do {
            try await control.runShortcut(named: "deploy", pane: nil)
            XCTFail("ran another server's alias")
        } catch let error as AgentControlError {
            guard case .notFound(kind: "shortcut", name: "deploy", _) = error else { return XCTFail("\(error)") }
        }
    }

    func testAgentListsTheServersAliasesWhenNoShortcutMatches() async throws {
        let (fixture, control) = try await makeControl(transport: Self.server(options: Self.buildAlias))
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.aliases["build"] != nil }
        XCTAssertTrue(loaded)

        do {
            try await control.runShortcut(named: "nope", pane: nil)
            XCTFail("ran an unknown shortcut")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .notFound(
                kind: "shortcut", name: "nope", hint: "Shortcuts: build (tmux): Make."
            ))
        }
    }

    /// The alias an approval card names is the one `run_shortcut` would run: by name, then by label, and none
    /// when a device shortcut has the title.
    func testTmuxAliasForShortcutResolvesAsRunningItDoes() async throws {
        let (fixture, control) = try await makeControl(transport: Self.server(options: Self.buildAlias))
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.aliases["build"] != nil }
        XCTAssertTrue(loaded)

        XCTAssertEqual(control.tmuxAlias(forShortcut: "build")?.sourceText, "make{Enter}")
        XCTAssertEqual(control.tmuxAlias(forShortcut: "Make")?.name, "build")
        XCTAssertNil(control.tmuxAlias(forShortcut: "nope"))
        fixture.model.setDeviceShortcuts([
            Shortcut(collection: .shell, title: "Make", sequence: .text("make", submit: true), sortIndex: 0),
        ])
        XCTAssertNil(control.tmuxAlias(forShortcut: "Make"), "a device shortcut by that title runs first")
    }

    /// An alias hidden from the palette on this device isn't the agent's to run either, by name or by label; one
    /// hidden on another server doesn't count.
    func testAgentSkipsAHiddenAlias() async throws {
        let (fixture, control) = try await makeControl(transport: Self.server(options: Self.buildAlias))
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.aliases["build"] != nil }
        XCTAssertTrue(loaded)

        fixture.model.setTmuxHiddenAliasKeys([ShortcutPaletteSource.favoriteKey(serverID: other.id, alias: "build")])
        XCTAssertEqual(control.tmuxAlias(forShortcut: "build")?.name, "build", "another server's hidden key")

        fixture.model.setTmuxHiddenAliasKeys([ShortcutPaletteSource.favoriteKey(serverID: server.id, alias: "build")])
        XCTAssertNil(control.tmuxAlias(forShortcut: "build"))
        XCTAssertNil(control.tmuxAlias(forShortcut: "Make"))
        for name in ["build", "Make"] {
            do {
                try await control.runShortcut(named: name, pane: nil)
                XCTFail("ran a hidden alias by \(name)")
            } catch {
                XCTAssertEqual(error as? AgentControlError, .notFound(
                    kind: "shortcut", name: name, hint: "There are no saved shortcuts."
                ))
            }
        }
    }

    func testAgentRefusesAnInsertAliasForNow() async throws {
        let (fixture, control) = try await makeControl(
            transport: Self.server(options: #"@voicemux-alias-ultra "label=think insert=ultrathink""#)
        )
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.aliases["ultra"] != nil }
        XCTAssertTrue(loaded)

        do {
            try await control.runShortcut(named: "ultra", pane: nil)
            XCTFail("ran an insert alias")
        } catch {
            XCTAssertEqual(error as? AgentControlError, .failed(
                "ultra puts text in the composer for the user to edit before sending, which the agent can't do. Ask the user to tap it instead of typing the text into the pane."
            ))
        }
    }

    func testGetSettingsReportsSources() async throws {
        let (fixture, control) = try await makeControl(transport: Self.server(options: "@voicemux-theme latte"))
        XCTAssertEqual(control.settingSources()[.theme], .builtIn, "nothing on screen has no tmux layer")
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.scalars.theme != nil }
        XCTAssertTrue(loaded)

        XCTAssertEqual(control.settings().theme, .voicemuxLight)
        XCTAssertEqual(control.settingSources()[.theme], .tmux)
        XCTAssertEqual(control.settingSources()[.fontSize], .builtIn)
    }

    func testAgentSettingChangeIsDeviceOverride() async throws {
        let (fixture, control) = try await makeControl(transport: Self.server(options: "@voicemux-theme latte"))
        try await control.openSession(server: "Build Host", session: "main")
        let loaded = await eventually { fixture.model.tmuxConfigs[self.server.id]?.scalars.theme != nil }
        XCTAssertTrue(loaded)

        await control.updateSettings(theme: .dracula, fontSize: nil)

        XCTAssertEqual(control.settings().theme, .dracula)
        XCTAssertEqual(control.settingSources()[.theme], .thisDevice)
        XCTAssertEqual(fixture.model.terminalSettings.overriddenKeys, [.theme], "only what the agent changed is pinned")
    }

    /// Sizes the shown tmux session and puts its pane's renderer in a window, so the pane takes input.
    private func showPane(of model: VoiceMuxRootModel) async throws -> UIWindow {
        let session = try XCTUnwrap(model.activeSessions.first)
        guard case .tmux(let tmuxModel) = model.terminalRuntime(for: session) else {
            XCTFail("expected a tmux runtime")
            throw CancellationError()
        }
        tmuxModel.terminalScreenAdapter.prepareInitialViewport(size: CGSize(width: 390, height: 600), scale: UIScreen.main.scale)
        for _ in 0..<200 where tmuxModel.session?.surfacesByPaneID[0] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pane = try XCTUnwrap(tmuxModel.session?.surfacesByPaneID[0], "the pane was never loaded")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let viewController = UIViewController()
        window.rootViewController = viewController
        viewController.view.addSubview(pane.renderer.view)
        window.isHidden = false
        for _ in 0..<200 where tmuxModel.terminalScreenAdapter.inputSurfaceID(forPane: 0) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(tmuxModel.terminalScreenAdapter.inputSurfaceID(forPane: 0))
        return window
    }
}

/// Answers given in order, then `then` for every later ask; `finish(with:)` changes `then`.
private final class ScriptedAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String]
    private var then: String

    init(_ answers: [String], then: String) {
        self.answers = answers
        self.then = then
    }

    func next() -> String {
        lock.withLock { answers.isEmpty ? then : answers.removeFirst() }
    }

    func finish(with answer: String) {
        lock.withLock { then = answer }
    }

    /// `prefix` followed by 1, 2, 3 and on, a new answer every time.
    static func counting(prefix: String) -> CountingAnswers { CountingAnswers(prefix: prefix) }
}

private final class CountingAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private let prefix: String
    private var count = 0

    init(prefix: String) { self.prefix = prefix }

    func next() -> String {
        lock.withLock {
            count += 1
            return "\(prefix)\(count)"
        }
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}

/// Counts the discoveries a root model runs.
private actor DiscoveryCounter {
    private(set) var count = 0

    func begin() { count += 1 }
}

/// A time the test moves on by hand, starting now.
@MainActor
private final class TestClock {
    private let start = ContinuousClock.now
    private var offset: Duration = .zero

    var now: ContinuousClock.Instant { start + offset }

    func advance(by duration: Duration) { offset += duration }
}
