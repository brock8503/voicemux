import UIKit
import XCTest
@testable import Remux

@MainActor
final class RemuxAppControlTests: XCTestCase {
    private let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
    private let other = SavedServer(displayName: "Mac Mini", host: "mini.example.test", username: "me")

    /// The scripted server's pane after a command: what capture-pane returns.
    /// The control holds its model weakly; the test keeps it.
    private var fixtures: [RootModelFixture] = []

    private nonisolated static let capturedText = "$ ls -la\ntotal 0\n$"

    private nonisolated static func reply(_ line: String) -> ScriptedTmuxServerTransport.Reply {
        if line.hasPrefix("list-windows -F '#{window_id} #{window_index}'") { return .body("@0 1") }
        if line.hasPrefix("capture-pane") { return .body(capturedText) }
        if line.hasPrefix("kill-session") { return .exit }
        return .body("")
    }

    private func makeControl(
        servers: [SavedServer]? = nil,
        transport: ScriptedTmuxServerTransport = ScriptedTmuxServerTransport(respond: RemuxAppControlTests.reply)
    ) async throws -> (RootModelFixture, RemuxAppControl) {
        let servers = servers ?? [server]
        let fixture = makeRootModelFixture(
            servers: servers,
            tmuxTransport: { transport },
            tmuxSessions: ["main", "logs"]
        )
        for server in servers { try await fixture.savePassword("demo-password", server.id) }
        await fixture.model.load()
        fixtures.append(fixture)
        let control = RemuxAppControl(
            model: fixture.model,
            settling: .init(firstLook: .milliseconds(10), interval: .milliseconds(20), limit: .seconds(2), surfaceWait: .seconds(5)),
            loadShortcuts: { [] }
        )
        return (fixture, control)
    }

    private func terminalState(_ control: RemuxAppControl, file: StaticString = #filePath, line: UInt = #line) throws -> AgentTerminalState {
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

        XCTAssertEqual(try RemuxAppControl.resolveWindow("2", in: windows).id, "@2")
        XCTAssertEqual(try RemuxAppControl.resolveWindow("@3", in: windows).id, "@3")
        XCTAssertEqual(try RemuxAppControl.resolveWindow("BUILD", in: windows).id, "@1")
        XCTAssertEqual(try RemuxAppControl.resolveWindow("builde", in: windows).id, "@2")
        XCTAssertThrowsError(try RemuxAppControl.resolveWindow("bui", in: windows)) { error in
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
        let transport = ScriptedTmuxServerTransport(respond: Self.reply)
        let (fixture, control) = try await makeControl(transport: transport)
        try await control.openSession(server: "Build Host", session: "main")
        let window = try await showPane(of: fixture.model)
        defer { window.isHidden = true }
        let sentBefore = await transport.lines.count

        let output = try await control.runCommand("ls -la", pane: nil)

        XCTAssertEqual(output, AgentPaneText(pane: "%0", text: Self.capturedText, truncated: false))
        let sent = await Array(transport.lines.dropFirst(sentBefore))
        let clear = try XCTUnwrap(sent.firstIndex { $0.contains("-t %0") && $0.contains("15") }, "\(sent)")
        let paste = try XCTUnwrap(sent.firstIndex { $0.contains("ls -la") }, "\(sent)")
        let enter = try XCTUnwrap(sent.lastIndex { $0.contains("-t %0") && $0.contains("0d") }, "\(sent)")
        let capture = try XCTUnwrap(sent.firstIndex { $0.hasPrefix("capture-pane") }, "\(sent)")
        XCTAssertLessThan(clear, paste, "\(sent)")
        XCTAssertLessThan(paste, enter, "\(sent)")
        XCTAssertLessThan(enter, capture, "\(sent)")
        XCTAssertTrue(sent[capture].contains("-t %0 -S -60"), sent[capture])
        XCTAssertFalse(sent.contains { $0.contains("1b") && $0.contains("send-keys") }, "no Escape: \(sent)")
    }

    func testReadPaneCapturesTheFocusedPane() async throws {
        let (_, control) = try await makeControl()
        try await control.openSession(server: "Build Host", session: "main")

        let text = try await control.readPane(nil, lines: 40)

        XCTAssertEqual(text, AgentPaneText(pane: "%0", text: Self.capturedText, truncated: false))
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
        XCTAssertEqual(try RemuxAppControl.input(for: AgentKeyParser.parse("C-c")), .text("\u{03}"))
        XCTAssertEqual(try RemuxAppControl.input(for: AgentKeyParser.parse("M-x")), .text("\u{1B}x"))
        XCTAssertEqual(try RemuxAppControl.input(for: AgentKeyParser.parse("q")), .text("q"))
        XCTAssertEqual(
            try RemuxAppControl.input(for: AgentKeyParser.parse("Enter")),
            .key(GhosttySurfaceKeyEvent(keyCode: .enter))
        )
        XCTAssertEqual(
            try RemuxAppControl.input(for: AgentKeyParser.parse("BTab")),
            .key(GhosttySurfaceKeyEvent(keyCode: .tab, mods: .shift))
        )
        XCTAssertEqual(
            try RemuxAppControl.input(for: AgentKeyParser.parse("C-Up")),
            .key(GhosttySurfaceKeyEvent(keyCode: .arrowUp, mods: .ctrl))
        )
        XCTAssertEqual(
            try RemuxAppControl.input(for: AgentKeyParser.parse("F5")),
            .key(GhosttySurfaceKeyEvent(keyCode: .f5))
        )
    }

    // MARK: Wiring

    func testRootModelRoutesAgentToolCallsAndCancelsApprovalsWhenTheConversationEnds() async throws {
        let (fixture, _) = try await makeControl()
        let model = fixture.model
        await model.agent.launch(mode: .text)
        XCTAssertEqual(model.agent.phase, .live)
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

        let reply = await fixture.model.router.handle(call)

        guard case .result(let json) = reply else { return XCTFail("expected a result, got \(reply)") }
        XCTAssertTrue(json.contains("Build Host"), json)
    }

    // MARK: Helpers

    /// Sizes the shown tmux session and puts its pane's renderer in a window, so the pane takes input.
    private func showPane(of model: RemuxRootModel) async throws -> UIWindow {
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
