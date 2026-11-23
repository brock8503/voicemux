import Combine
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
        let announcements: Announcements
    }

    @MainActor final class Announcements {
        var posted: [String] = []
    }

    private static func runCommand(_ command: String, id: String = "t1") -> AgentScript.Emission {
        .toolCall(id: id, name: "run_command", arguments: .object(["command": .string(command)]))
    }

    /// The host server holds `host_run` call t9, whose command carries a token.
    private static let hostRun = AgentScript.Emission.mcpApproval(
        id: "t9", name: "host_run",
        arguments: .object([
            "target": .string("work:2"), "command": .string("echo ghp_abcdefghijklmnopqrstuvwxyz0123456789"),
        ]),
        server: "mac-mini"
    )

    private func makeHarness(
        clock: ManualClock = ManualClock(),
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) -> Harness {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, match: "go", emit: [Self.runCommand("make serve ENV=staging")]),
            .init(on: .text, match: "again", emit: [Self.runCommand("rm -rf build")]),
            .init(on: .text, match: "host", emit: [Self.hostRun]),
            .init(on: .text, match: "both", emit: [Self.runCommand("make test", id: "t9"), Self.hostRun]),
        ])
        let (session, transport) = makeSession(script: script)
        let control = FakeRemuxAppControl()
        control.screenValue = Self.screen
        let center = AgentApprovalCenter()
        let router = RemuxToolRouter(control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: IdentityRedactor())
        session.toolHandler = { await router.handle($0) }
        let coordinator = AgentApprovalCoordinator(center: center, router: router, session: session, clock: clock)
        let announcements = Announcements()
        let store = AgentApprovalCardStore(
            center: center, coordinator: coordinator, session: session, screen: { control.screen }, now: now,
            announce: { announcements.posted.append($0) }
        )
        return Harness(
            store: store, coordinator: coordinator, session: session, transport: transport, control: control, center: center,
            announcements: announcements
        )
    }

    private func start(_ h: Harness) async {
        await h.session.launch(mode: .text)
        // The script answers the start with `.live`; send only once it has landed, so no call races the phase.
        let live = await agentWaitUntil { h.session.phase == .live }
        XCTAssertTrue(live, "the conversation went live")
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
        let expired = await agentWaitUntil { h.coordinator.isExpired("t1", in: h.session.conversation) }
        XCTAssertTrue(expired)
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .expired)
        XCTAssertEqual(h.store.content(for: "t1")?.title, "Run a command", "the card keeps its copy after the request leaves the queue")
    }

    func testACallCancelledByTheEndOfTheConversationIsMarkedCancelled() async throws {
        let h = makeHarness()
        await start(h)
        await h.session.end()
        let record = try XCTUnwrap(record(h))
        XCTAssertEqual(h.store.state(for: record), .cancelled)
        XCTAssertFalse(h.store.acceptsRun("t1"))
        h.store.approve("t1")
        XCTAssertEqual(h.store.state(for: record), .cancelled, "the tap was taken up instead of refused")
        XCTAssertTrue(h.control.calls.isEmpty)
    }

    func testACallAwaitingApprovalWithoutARequestIsLeftToTheToolCard() {
        let h = makeHarness()
        let mcp = AgentToolRecord(id: "m1", name: "github.create_issue", summary: "", status: .awaitingApproval)
        XCTAssertNil(h.store.state(for: mcp))
    }

    // MARK: MCP approvals

    private func startHost(_ h: Harness, _ text: String = "host") async {
        await h.session.launch(mode: .text)
        let live = await agentWaitUntil { h.session.phase == .live }
        XCTAssertTrue(live, "the conversation went live")
        await h.session.send(text)
    }

    /// The app and the host server can both reach the tmux session on screen; each card names its path.
    func testMCPApprovalCardNamesHostServer() async throws {
        let h = makeHarness()
        await startHost(h, "both")
        XCTAssertEqual(h.store.content(for: "mcp:t9"), AgentApprovalCardStore.Content(
            toolName: "host_run",
            title: "Run a command on the host",
            detail: "echo [redacted]",
            location: "on mac-mini via host server",
            confirmVerb: "Run",
            isMCP: true
        ))
        XCTAssertEqual(h.store.content(for: "t9")?.location, "in 2:server · ~/svc/api", "the client card names the app's pane")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(h.session.toolRecord("mcp:t9"))), .pending)
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(h.session.toolRecord("t9"))), .pending)
        XCTAssertTrue(h.announcements.posted.contains("Approval needed: Run a command on the host"))
    }

    /// The same call id from both paths keeps apart cards: answering the MCP card leaves the client card waiting.
    func testClientAndMCPCardsUnderOneIDStayApart() async throws {
        let h = makeHarness()
        await startHost(h, "both")
        XCTAssertNotEqual(h.store.identity(for: "t9"), h.store.identity(for: "mcp:t9"))
        XCTAssertEqual(h.store.content(for: "t9")?.detail, "make test")

        h.store.deny("mcp:t9")
        let denied = await agentWaitUntil { h.transport.mcpApprovals["t9"] == false }
        XCTAssertTrue(denied)
        XCTAssertNil(h.store.state(for: try XCTUnwrap(h.session.toolRecord("mcp:t9"))), "an answered MCP call is a tool card")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(h.session.toolRecord("t9"))), .pending)
        XCTAssertTrue(h.transport.sentToolResults.isEmpty)
    }

    /// An MCP approval that arrives while the app is in the background waits; back in the foreground, its card
    /// is up and answers the host server while the conversation is live. Nothing in the app pauses the
    /// conversation's events in the background, so the request is queued as it arrives and only the card's
    /// view is missing until the drawer shows again.
    func testMCPApprovalShownAfterReturningToForeground() async throws {
        var now = ContinuousClock.now
        let clock = ManualClock()
        let h = makeHarness(clock: clock, now: { now })
        await startHost(h)
        // Away for a minute, under the expiry: no card view has appeared.
        clock.advance(by: .seconds(60))
        now += .seconds(60)
        try? await Task.sleep(for: .milliseconds(30))

        let record = try XCTUnwrap(h.session.toolRecord("mcp:t9"))
        XCTAssertEqual(h.session.phase, .live)
        XCTAssertEqual(h.store.state(for: record), .pending)
        XCTAssertEqual(h.coordinator.reviewRequest?.id, "mcp:t9", "the dock offers it for review")
        h.store.cardAppeared("mcp:t9")
        XCTAssertFalse(h.store.acceptsRun("mcp:t9"), "Run is held when the card first shows")
        now += AgentApprovalCardStore.runHold
        h.store.approve("mcp:t9")
        let answered = await agentWaitUntil { h.transport.mcpApprovals["t9"] == true }
        XCTAssertTrue(answered)

        // A conversation that ended while the app was away leaves the card cancelled, with nothing sent.
        let g = makeHarness()
        await startHost(g)
        await g.session.end()
        XCTAssertEqual(g.store.state(for: try XCTUnwrap(g.session.toolRecord("mcp:t9"))), .cancelled)
        XCTAssertFalse(g.store.acceptsRun("mcp:t9"))
        XCTAssertTrue(g.transport.mcpApprovals.isEmpty)
    }

    // MARK: Reused call ids

    /// Each conversation's `t1` gets its own card, and Run approves the call that card shows.
    func testACallIDReusedInTheNextConversationShowsAndRunsTheNewCall() async throws {
        let h = makeHarness()
        await start(h)
        XCTAssertEqual(h.store.content(for: "t1")?.detail, "make serve ENV=staging")
        await h.session.end()

        await h.session.launch(mode: .text)
        XCTAssertNil(h.store.content(for: "t1"), "the last conversation's card carried over")
        await h.session.send("again")
        XCTAssertEqual(h.store.content(for: "t1")?.detail, "rm -rf build")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .pending)

        h.store.approve("t1")
        let ran = await agentWaitUntil { h.session.toolRecord("t1")?.status == .done }
        XCTAssertTrue(ran)
        XCTAssertEqual(h.control.calls.filter { $0.hasPrefix("runCommand") }, ["runCommand(rm -rf build, pane: %3)"])
    }

    /// Within one conversation, a new request under a used id replaces the card's copy, gives the card a new
    /// view identity, and holds Run again.
    func testANewRequestUnderTheSameIDReplacesTheCopy() async throws {
        var clock = ContinuousClock.now
        let h = makeHarness(now: { clock })
        await start(h)
        let firstIdentity = h.store.identity(for: "t1")
        h.store.deny("t1")
        let denied = await agentWaitUntil { h.session.toolRecord("t1")?.status == .denied }
        XCTAssertTrue(denied)

        await h.session.send("again")
        XCTAssertEqual(h.store.content(for: "t1")?.detail, "rm -rf build")
        XCTAssertNotEqual(h.store.identity(for: "t1"), firstIdentity, "VoiceOver would stay on a Run that changed")
        XCTAssertFalse(h.store.acceptsRun("t1"), "Run took a tap meant for the copy it replaced")
        h.store.approve("t1")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .pending)
        clock = clock + AgentApprovalCardStore.runHold
        XCTAssertTrue(h.store.acceptsRun("t1"))
    }

    /// The store hands the coordinator the request its card showed, so a tap can't approve another.
    func testRunApprovesOnlyTheRequestTheCardShowed() async throws {
        let h = makeHarness()
        await start(h)
        let shown = h.center.pending[0]
        // The agent's call is swapped under the same id between the tap and the coordinator's check.
        h.store.approve("t1")
        h.center.resolve(id: "t1", approved: false)
        let swapped = AgentApprovalRequest(
            id: "t1", toolName: shown.toolName, title: shown.title, detail: "rm -rf build", target: shown.target,
            scope: shown.scope, isMCP: false,
            call: AgentToolCall(id: "t1", name: "run_command", arguments: Data(#"{"command":"rm -rf build"}"#.utf8), expectsResponse: true),
            enqueuedAt: shown.enqueuedAt, conversation: shown.conversation
        )
        h.center.enqueue(swapped)

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(h.control.calls.filter { $0.hasPrefix("runCommand") }.isEmpty, "\(h.control.calls)")
        XCTAssertEqual(h.center.pending.map(\.detail), ["rm -rf build"])
    }

    // MARK: Running

    func testAnApprovedCallReadsRunningUntilItIsAnswered() async throws {
        let h = makeHarness()
        h.control.hangingMethods = ["runCommand"]
        await start(h)
        h.store.approve("t1")
        let running = await agentWaitUntil { h.store.state(for: h.session.toolRecord("t1")!) == .running }
        XCTAssertTrue(running)
        XCTAssertFalse(h.store.acceptsRun("t1"))
        XCTAssertEqual(AgentApprovalCardView.runningLabel, "running…")
    }

    // MARK: VoiceOver

    func testAQueuedRequestIsAnnounced() async throws {
        let h = makeHarness()
        await start(h)
        XCTAssertEqual(h.announcements.posted, ["Approval needed: Run a command"])
        h.store.deny("t1")
        _ = await agentWaitUntil { h.session.toolRecord("t1")?.status == .denied }
        XCTAssertEqual(h.announcements.posted.count, 1, "an answer isn't announced")
    }

    // MARK: Marks

    /// The last conversation's cancelled `t1` doesn't mark the next conversation's `t1`.
    func testACancelledMarkStaysWithItsConversation() async throws {
        let h = makeHarness()
        await start(h)
        await h.session.end()
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .cancelled)

        await h.session.launch(mode: .text)
        await h.session.send("again")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .pending)
    }

    // MARK: Ordering

    /// A record awaiting approval before its request is queued shows the card once the queue publishes, and the
    /// store announces the change so the row redraws.
    func testTheCardComesWhenTheQueueCatchesUpWithTheRecord() async throws {
        let h = makeHarness()
        let record = AgentToolRecord(id: "q1", name: "run_command", summary: "", status: .awaitingApproval)
        XCTAssertNil(h.store.state(for: record))
        var announced = 0
        let observation = h.store.objectWillChange.sink { announced += 1 }
        h.center.enqueue(Self.request("q1", conversation: h.session.conversation))
        XCTAssertGreaterThan(announced, 0)
        XCTAssertEqual(h.store.state(for: record), .pending)
        observation.cancel()
    }

    /// A request queued before its record says it awaits approval shows the card as soon as the record does.
    func testTheCardComesWhenTheRecordCatchesUpWithTheQueue() async throws {
        let h = makeHarness()
        h.center.enqueue(Self.request("q1", conversation: h.session.conversation))
        let running = AgentToolRecord(id: "q1", name: "run_command", summary: "", status: .running)
        XCTAssertNil(h.store.state(for: running), "a running record is still a tool card")
        var awaiting = running
        awaiting.status = .awaitingApproval
        XCTAssertEqual(h.store.state(for: awaiting), .pending)
    }

    private static func request(_ id: String, conversation: Int) -> AgentApprovalRequest {
        let call = AgentToolCall(id: id, name: "run_command", arguments: Data(#"{"command":"make"}"#.utf8), expectsResponse: true)
        var request = AgentApprovalRequest(
            id: id, toolName: "run_command", title: "Run command", detail: "make", target: .pane("%3"),
            scope: nil, isMCP: false, call: call
        )
        request.conversation = conversation
        return request
    }

    // MARK: Run hold

    func testRunIgnoresTapsJustAfterTheCardShowsAndAfterAReviewScroll() async throws {
        var clock = ContinuousClock.now
        let h = makeHarness(now: { clock })
        await start(h)

        h.store.cardAppeared("t1")
        XCTAssertFalse(h.store.acceptsRun("t1"))
        h.store.approve("t1")
        XCTAssertEqual(h.store.state(for: try XCTUnwrap(record(h))), .pending, "a tap during the hold was taken")
        clock = clock + AgentApprovalCardStore.runHold
        XCTAssertTrue(h.store.acceptsRun("t1"))

        h.session.reviewTargetID = "t1"
        h.session.reviewTargetID = nil
        XCTAssertFalse(h.store.acceptsRun("t1"), "Run took a tap right after the review scroll")
        clock = clock + AgentApprovalCardStore.runHold
        XCTAssertTrue(h.store.acceptsRun("t1"))

        h.store.cardAppeared("t1")
        XCTAssertTrue(h.store.acceptsRun("t1"), "showing again doesn't hold Run again")
    }
}
