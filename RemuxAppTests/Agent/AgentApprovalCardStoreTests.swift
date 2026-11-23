import XCTest
@testable import Remux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

@MainActor
final class AgentApprovalCardStoreTests: XCTestCase {
    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [AgentWindowSummary(id: "@3", index: 2, name: "server", active: true)],
        focusedWindow: "@3", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@3", command: "zsh", path: "/home/kim/svc/api", active: true)]
    ))

    private struct Harness {
        let store: AgentApprovalCardStore
        let coordinator: AgentApprovalCoordinator
        let session: AgentSession
        let transport: ScriptedAgentTransport
        let control: FakeRemuxAppControl
        let center: AgentApprovalCenter
    }

    private func makeHarness(clock: ManualClock = ManualClock()) -> Harness {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, match: "go", emit: [
                .toolCall(id: "t1", name: "run_command", arguments: .object(["command": .string("make serve ENV=staging")])),
            ]),
        ])
        let (session, transport) = makeSession(script: script)
        let control = FakeRemuxAppControl()
        control.screenValue = Self.screen
        let center = AgentApprovalCenter()
        let router = RemuxToolRouter(control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: IdentityRedactor())
        session.toolHandler = { await router.handle($0) }
        let coordinator = AgentApprovalCoordinator(center: center, router: router, session: session, clock: clock)
        let store = AgentApprovalCardStore(center: center, coordinator: coordinator, screen: { control.screen })
        return Harness(store: store, coordinator: coordinator, session: session, transport: transport, control: control, center: center)
    }

    private func start(_ h: Harness) async {
        await h.session.launch(mode: .text)
        await h.session.send("go")
    }

    private func record(_ h: Harness, _ id: String = "t1") -> AgentToolRecord? {
        h.session.toolRecord(id)
    }

    func testAWaitingCallShowsAPendingCardWithItsCopy() async throws {
        let h = makeHarness()
        await start(h)
        let record = try XCTUnwrap(record(h))
        XCTAssertEqual(h.store.state(for: record), .pending)
        XCTAssertEqual(h.store.content(for: "t1"), AgentApprovalCardStore.Content(
            toolName: "run_command",
            title: "Run a command",
            detail: "make serve ENV=staging",
            location: "in 2:server · ~/svc/api",
            confirmVerb: "Run",
            isMCP: false
        ))
    }

    func testApproveTakesTheButtonsAwayAtOnceAndRunsTheCallOnce() async throws {
        let h = makeHarness()
        await start(h)
        h.store.approve("t1")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .answering, "a second tap must find the buttons off")
        h.store.approve("t1")
        h.store.deny("t1")

        let ran = await agentWaitUntil { h.session.toolRecord("t1")?.status == .done }
        XCTAssertTrue(ran)
        XCTAssertEqual(h.control.calls.filter { $0.hasPrefix("runCommand") }.count, 1)
        XCTAssertEqual(h.transport.sentToolResults, ["t1"])
        XCTAssertNil(h.store.state(for: try XCTUnwrap(record(h))), "a resolved call is drawn as a tool card")
    }

    func testDenyTellsTheAgentAndNeverRuns() async throws {
        let h = makeHarness()
        await start(h)
        h.store.deny("t1")
        let denied = await agentWaitUntil { h.session.toolRecord("t1")?.status == .denied }
        XCTAssertTrue(denied)
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertEqual(h.transport.toolReplies["t1"], .failure(message: AgentApprovalCoordinator.deniedMessage, userRejected: true))
        XCTAssertNil(h.store.state(for: try XCTUnwrap(record(h))))
    }

    func testAnExpiredCallStaysACardMarkedExpired() async throws {
        let clock = ManualClock()
        let h = makeHarness(clock: clock)
        await start(h)
        clock.advance(by: AgentApprovalCoordinator.expiry + .seconds(1))
        let expired = await agentWaitUntil { h.coordinator.expired.contains("t1") }
        XCTAssertTrue(expired)
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .expired)
        XCTAssertEqual(h.store.content(for: "t1")?.title, "Run a command", "the card keeps its copy after the request leaves the queue")
    }

    func testACallCancelledByTheEndOfTheConversationIsMarkedCancelled() async throws {
        let h = makeHarness()
        await start(h)
        await h.session.end()
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .cancelled)
        h.store.approve("t1")
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(h.control.calls.isEmpty)
    }

    func testACallAwaitingApprovalWithoutARequestIsLeftToTheToolCard() {
        let h = makeHarness()
        let mcp = AgentToolRecord(id: "m1", name: "github.create_issue", summary: "", status: .awaitingApproval)
        XCTAssertNil(h.store.state(for: mcp))
    }
}
