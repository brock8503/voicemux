import XCTest
@testable import VoiceMux

/// What the agent's tools say once tmux changes under them (live pass 3, 2026-12-13): a session killed on the server
/// read as "still connecting", get_screen_state listed it with no windows and no word that it had ended, list_sessions
/// with no server said only "server is required" while a terminal was open, and a zoomed window wasn't marked.
@MainActor
final class AgentSessionGoneRepliesTests: XCTestCase {
    private let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
    private var fixtures: [RootModelFixture] = []

    private struct Unredacted: AgentOutputRedacting {
        func scrub(_ text: String) -> String { text }
    }

    private func openSession() async throws -> (VoiceMuxAppControl, VoiceMuxRootModel) {
        let transport = ScriptedTmuxServerTransport { _ in .body("") }
        let fixture = makeRootModelFixture(servers: [server], tmuxTransport: { _ in transport }, tmuxSessions: ["main"])
        try await fixture.savePassword("demo-password", server.id)
        await fixture.model.load()
        fixtures.append(fixture)
        let control = VoiceMuxAppControl(model: fixture.model, loadShortcuts: { [] })
        try await control.openSession(server: "Build Host", session: "main")
        return (control, fixture.model)
    }

    private func disconnect(_ model: VoiceMuxRootModel, _ kind: TerminalDisconnectReason.Kind) throws {
        let session = try XCTUnwrap(model.activeSessions.first)
        _ = model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: session.id, instanceID: session.instanceID,
            state: .disconnected(TerminalDisconnectReason(kind: kind, message: "gone")), source: .runtime
        ))
    }

    private func failure(of body: () async throws -> Void) async -> AgentControlError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? AgentControlError
        }
    }

    func testAnEndedSessionSaysItEndedNotThatItIsConnecting() async throws {
        let (control, model) = try await openSession()
        try disconnect(model, .sessionEnded)

        let read = await failure { _ = try await control.readPane(nil, lines: 5) }
        XCTAssertEqual(read, .failed(
            "Session main has ended on Build Host: it is no longer running. Use list_sessions and open_session for "
                + "another, or go_home."
        ))
        guard case .terminal(let state) = control.screen else { return XCTFail("left the terminal") }
        XCTAssertEqual(state.connection, "ended")
        XCTAssertEqual(state.windows, [])
        XCTAssertEqual(state.panes, [])
    }

    func testAnEndedSessionCanStillBeClosed() async throws {
        let (control, model) = try await openSession()
        try disconnect(model, .sessionEnded)

        try await control.disconnect(nil)
        XCTAssertEqual(model.activeSessions.count, 0, "the ended session is still open")
    }

    /// An unreachable server, not a dropped connection: a drop starts a reconnect at once, which in a test opens a
    /// second tmux client on the fixture's one transport, and two readers of its stream crash the test host.
    func testAnUnreachableServerSaysTheSessionIsDisconnected() async throws {
        let (control, model) = try await openSession()
        try disconnect(model, .serverUnreachable)

        let read = await failure { _ = try await control.readPane(nil, lines: 5) }
        XCTAssertEqual(read, .failed(
            "Session main on Build Host is disconnected; the app shows why. Try again once it reconnects."
        ))
    }

    func testAConnectedSessionHasNoConnectionField() async throws {
        let (control, _) = try await openSession()
        guard case .terminal(let state) = control.screen else { return XCTFail("no terminal") }
        XCTAssertNil(state.connection)
        let json = String(bytes: try JSONEncoder().encode(state), encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("connection"), json)
        XCTAssertFalse(json.contains("zoomed"), "an unzoomed window is marked: \(json)")
    }

    func testAZoomedWindowIsMarkedAndOthersAreNot() throws {
        let windows = [
            AgentWindowSummary(id: "@1", index: 1, name: "shell", active: true, zoomed: true),
            AgentWindowSummary(id: "@2", index: 2, name: "logs", active: false)
        ]
        let json = String(bytes: try JSONEncoder().encode(windows), encoding: .utf8) ?? ""
        XCTAssertEqual(json.components(separatedBy: "\"zoomed\":true").count, 2, json)
        XCTAssertFalse(json.contains("\"zoomed\":false"), json)
    }

    func testListSessionsWithoutAServerUsesTheOpenTerminals() async {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = .terminal(AgentTerminalState(
            server: "mac-mini", session: "work", backend: .tmux, windows: [], focusedWindow: nil, focusedPane: nil,
            panes: []
        ))
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: AgentApprovalCenter(), redactor: Unredacted()
        )
        let call = AgentToolCall(id: "c1", name: "list_sessions", arguments: Data("{}".utf8), expectsResponse: true)
        _ = await router.handle(call)
        XCTAssertEqual(control.calls, ["sessions(mac-mini)"])

        control.screenValue = .home
        let home = await router.handle(call)
        XCTAssertEqual(home, .failure(
            message: "server is required on the home screen: use a name from list_servers.", userRejected: false
        ))
    }
}
