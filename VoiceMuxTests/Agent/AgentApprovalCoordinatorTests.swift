import XCTest
@testable import VoiceMux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

@MainActor
final class AgentApprovalCoordinatorTests: XCTestCase {
    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true),
            AgentWindowSummary(id: "@3", index: 2, name: "server", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true)]
    ))

    @MainActor private struct Harness {
        let coordinator: AgentApprovalCoordinator
        let session: AgentSession
        let transport: ScriptedAgentTransport
        let control: FakeVoiceMuxAppControl
        let center: AgentApprovalCenter
        let router: VoiceMuxToolRouter
        /// The records the script's "go" makes: its calls', and its MCP approvals' under `mcp:`.
        let recordIDs: [String]

        /// The request waiting under `id` as its card would show it, or one that matches nothing.
        func expected(_ id: String) -> AgentApprovalCoordinator.Expected {
            if let waiting = center.pending.first(where: { $0.id == id }) { return AgentApprovalCoordinator.Expected(waiting) }
            let call = AgentToolCall(id: id, name: "none", arguments: Data("{}".utf8), expectsResponse: true)
            return AgentApprovalCoordinator.Expected(id: id, conversation: -2, call: call, detail: "")
        }

        func approve(_ id: String) async { await coordinator.approve(expected(id)) }
        func deny(_ id: String) async { await coordinator.deny(expected(id)) }
    }

    /// A conversation that goes live on start and, on the text "go", makes `calls` in order.
    private func makeHarness(
        _ calls: [(id: String, name: String, arguments: JSONValue)],
        after: [AgentScript.Emission] = [],
        clock: ManualClock = ManualClock()
    ) -> Harness {
        let script = AgentScript(steps: [
            .init(on: .start, emit: [.phase(.live)]),
            .init(on: .text, match: "go", emit: calls.map { .toolCall(id: $0.id, name: $0.name, arguments: $0.arguments) } + after),
        ])
        let (session, transport) = makeSession(script: script)
        let control = FakeVoiceMuxAppControl()
        control.screenValue = Self.screen
        let center = AgentApprovalCenter()
        let router = VoiceMuxToolRouter(control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: IdentityRedactor())
        session.toolHandler = { await router.handle($0) }
        let coordinator = AgentApprovalCoordinator(center: center, router: router, session: session, clock: clock)
        let mcpIDs = after.compactMap { emission -> String? in
            if case .mcpApproval(let id, _, _) = emission { return "mcp:\(id)" }
            return nil
        }
        return Harness(
            coordinator: coordinator, session: session, transport: transport, control: control, center: center,
            router: router, recordIDs: calls.map(\.id) + mcpIDs
        )
    }

    private static let typeLs: (id: String, name: String, arguments: JSONValue) =
        ("c1", "type_text", .object(["text": .string("ls"), "submit": .bool(true)]))
    private static let closeServer: (id: String, name: String, arguments: JSONValue) =
        ("c2", "close_window", .object(["window": .string("2")]))

    private func ids(_ marks: Set<AgentApprovalCoordinator.Mark>) -> Set<String> {
        Set(marks.map(\.id))
    }

    private func start(_ harness: Harness) async {
        await harness.session.launch(mode: .text)
        // The script answers the start with `.live`; send only once it has landed, so no call races the phase.
        let live = await agentWaitUntil { harness.session.phase == .live }
        XCTAssertTrue(live, "the conversation went live")
        await harness.session.send("go")
        // The calls reach the session through the transport's events task, and the router decides each a moment
        // later: tests read the approvals once every call has been decided. A test whose call stays undecided waits
        // out the limit and goes on.
        _ = await agentWaitUntil {
            harness.recordIDs.allSatisfy { id in
                harness.session.toolRecord(id).map { $0.status != .running } ?? false
            }
        }
    }

    func testApproveExecutesStoredCallAndResolves() async {
        let h = makeHarness([Self.typeLs])
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.id), ["c1"])
        XCTAssertEqual(h.session.toolRecord("c1")?.status, .awaitingApproval)

        await h.approve("c1")

        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: true, pane: %3)"])
        XCTAssertEqual(h.transport.toolReplies["c1"], .result(#"{"ok":true}"#))
        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
        XCTAssertEqual(h.session.toolRecord("c1")?.status, .done)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testDenySendsUserRejected() async {
        let h = makeHarness([Self.typeLs])
        await start(h)

        await h.deny("c1")

        XCTAssertEqual(h.transport.toolReplies["c1"], .failure(message: "The user denied this action.", userRejected: true))
        XCTAssertEqual(h.session.toolRecord("c1")?.status, .denied)
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testDoubleApproveRunsOnce() async {
        let h = makeHarness([Self.typeLs])
        await start(h)

        async let first: Void = h.approve("c1")
        async let second: Void = h.approve("c1")
        _ = await (first, second)
        await h.approve("c1")

        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: true, pane: %3)"])
        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
    }

    func testApproveAfterTargetClosedFails() async {
        let h = makeHarness([Self.closeServer])
        await start(h)
        XCTAssertEqual(h.center.pending.first?.target, .window("@3"))
        guard case .terminal(var state) = h.control.screenValue else { return XCTFail("no terminal") }
        state.windows.removeAll { $0.id == "@3" }
        h.control.screenValue = .terminal(state)

        await h.approve("c2")

        let message = "The window this was approved for no longer exists."
        XCTAssertEqual(h.transport.toolReplies["c2"], .failure(message: message, userRejected: false))
        XCTAssertEqual(h.session.toolRecord("c2")?.status, .failed(message))
        XCTAssertTrue(h.control.calls.isEmpty)
    }

    func testEndingConversationCancelsPendingApprovals() async {
        let h = makeHarness([Self.typeLs, Self.closeServer])
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.id), ["c1", "c2"])

        await h.session.end()

        XCTAssertTrue(h.center.pending.isEmpty)
        XCTAssertEqual(ids(h.coordinator.cancelled), ["c1", "c2"])
        for id in ["c1", "c2"] {
            guard case .failed? = h.session.toolRecord(id)?.status else {
                return XCTFail("\(id): \(String(describing: h.session.toolRecord(id)?.status))")
            }
        }
        await h.approve("c1")
        await h.deny("c2")
        XCTAssertTrue(h.control.calls.isEmpty, "the tool never runs")
        XCTAssertEqual(h.transport.sentToolResults, [], "nothing is sent to a dead session")
    }

    func testFailedConversationCancelsPendingApprovals() async {
        let h = makeHarness([Self.typeLs], after: [.phase(.failed(message: "The connection dropped."))])
        await start(h)
        // The failure follows the call through the events task.
        let failed = await agentWaitUntil { h.session.phase == .failed(message: "The connection dropped.") }
        XCTAssertTrue(failed, "\(h.session.phase)")

        XCTAssertTrue(h.center.pending.isEmpty)
        XCTAssertEqual(ids(h.coordinator.cancelled), ["c1"])
        guard case .failed? = h.session.toolRecord("c1")?.status else {
            return XCTFail(String(describing: h.session.toolRecord("c1")?.status))
        }
        await h.approve("c1")
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertEqual(h.transport.sentToolResults, [])
    }

    func testApprovalQueuedAfterTheEndIsCancelled() async {
        let h = makeHarness([Self.typeLs])
        let router = h.router
        // The conversation ends before the router sees the call; it is refused instead of queued.
        h.session.toolHandler = { [weak session = h.session] call in
            await session?.end()
            return await router.handle(call)
        }
        await start(h)

        XCTAssertTrue(h.center.pending.isEmpty)
        XCTAssertEqual(h.transport.toolReplies["c1"], .failure(message: VoiceMuxToolRouter.conversationEndedMessage, userRejected: false))
        XCTAssertNotEqual(h.session.toolRecord("c1")?.status, .awaitingApproval)
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertEqual(h.transport.sentToolResults, [])
    }

    /// A call stamped while its conversation was current that reaches the queue only after it ended is swept.
    func testApprovalStampedBeforeTheEndThatLandsAfterIsCancelled() async {
        let h = makeHarness([])
        await h.session.launch(mode: .text)
        var late = AgentApprovalRequest(
            id: "late", toolName: "close_pane", title: "Close pane", detail: "%3", target: .pane("%3"), scope: nil,
            isMCP: false, call: AgentToolCall(id: "late", name: "close_pane", arguments: Data(#"{"pane":"%3"}"#.utf8), expectsResponse: true)
        )
        late.conversation = h.session.conversation
        await h.session.end()
        h.center.enqueue(late)

        let swept = await agentWaitUntil { h.center.pending.isEmpty }
        XCTAssertTrue(swept)
        XCTAssertEqual(ids(h.coordinator.cancelled), ["late"])
        XCTAssertTrue(h.control.calls.isEmpty)
    }

    /// A read or navigate call that lands after the transport reports the end, before `end` runs, is refused.
    func testACallAfterTheTransportReportsTheEndIsRefused() async {
        for ending in [AgentPhase.ended(reason: nil), .failed(message: "The connection dropped.")] {
            let h = makeHarness(
                [],
                after: [.phase(ending), .delay(milliseconds: 50), .toolCall(id: "r1", name: "get_screen_state", arguments: .object([:]))]
            )
            await start(h)
            XCTAssertEqual(h.session.phase, ending)

            XCTAssertEqual(
                h.transport.toolReplies["r1"],
                .failure(message: VoiceMuxToolRouter.conversationEndedMessage, userRejected: false),
                "\(ending)"
            )
            XCTAssertTrue(h.control.calls.isEmpty, "\(ending)")
        }
    }

    func testHighlightFollowsFirstPending() async {
        let h = makeHarness([Self.typeLs, Self.closeServer])
        XCTAssertNil(h.coordinator.highlightTarget)
        await start(h)
        XCTAssertEqual(h.coordinator.highlightTarget, .pane("%3"))

        await h.deny("c1")
        XCTAssertEqual(h.coordinator.highlightTarget, .window("@3"))

        await h.deny("c2")
        XCTAssertNil(h.coordinator.highlightTarget)
    }

    func testApprovalExpiresAfter110Seconds() async {
        let clock = ManualClock()
        let h = makeHarness([Self.typeLs], clock: clock)
        await start(h)

        clock.advance(by: .seconds(109))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(h.coordinator.expired.isEmpty)
        XCTAssertEqual(h.center.pending.map(\.id), ["c1"])

        clock.advance(by: .seconds(2))
        let expired = await agentWaitUntil { ids(h.coordinator.expired) == ["c1"] && h.transport.toolReplies["c1"] != nil }
        XCTAssertTrue(expired)
        XCTAssertEqual(h.transport.toolReplies["c1"], .failure(message: "The approval timed out.", userRejected: false))
        XCTAssertEqual(h.session.toolRecord("c1")?.status, .failed("The approval timed out."))
        XCTAssertTrue(h.center.pending.isEmpty)
        await h.approve("c1")
        XCTAssertTrue(h.control.calls.isEmpty, "an expired approval can't run")
        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
    }

    func testAnsweredApprovalDoesNotExpire() async {
        let clock = ManualClock()
        let h = makeHarness([Self.typeLs], clock: clock)
        await start(h)
        await h.deny("c1")

        clock.advance(by: .seconds(200))
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertTrue(h.coordinator.expired.isEmpty)
        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
    }

    func testApproveTappedAsExpiryFiresRunsOnce() async {
        let clock = ManualClock()
        let h = makeHarness([Self.typeLs], clock: clock)
        await start(h)

        clock.advance(by: .seconds(111))
        await h.approve("c1")
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: true, pane: %3)"])
        XCTAssertTrue(h.coordinator.expired.isEmpty, "only a request the router dequeued for expiry counts as expired")
        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
        XCTAssertEqual(h.transport.toolReplies["c1"], .result(#"{"ok":true}"#))
    }

    func testDenyAfterExpiryDoesNothing() async {
        let clock = ManualClock()
        let h = makeHarness([Self.typeLs], clock: clock)
        await start(h)
        clock.advance(by: .seconds(111))
        let expired = await agentWaitUntil { h.transport.toolReplies["c1"] != nil }
        XCTAssertTrue(expired)

        await h.deny("c1")

        XCTAssertEqual(h.transport.sentToolResults, ["c1"])
        XCTAssertEqual(h.transport.toolReplies["c1"], .failure(message: "The approval timed out.", userRejected: false))
        XCTAssertEqual(h.session.toolRecord("c1")?.status, .failed("The approval timed out."))
    }

    func testCallStillDecidingWhenTheNextConversationStartsIsRefused() async {
        for answer in ["zsh", "vim"] {
            let h = makeHarness([("c1", "run_command", .object(["command": .string("ls")]))])
            let gate = AgentTestGate()
            h.control.foregroundAnswer = { await gate.wait(); return answer }
            await h.session.launch(mode: .text)
            // Text sent before the conversation is live is kept unsent, so "go" would never reach the script.
            let wentLive = await agentWaitUntil { h.session.phase == .live }
            XCTAssertTrue(wentLive, answer)
            let sending = Task { await h.session.send("go") }
            let reached = await gate.reached()
            XCTAssertTrue(reached)

            await h.session.end()
            await h.session.launch(mode: .text)
            let live = await agentWaitUntil { h.session.phase == .live }
            XCTAssertTrue(live, answer)
            gate.open()
            await sending.value
            let replied = await agentWaitUntil { h.transport.toolReplies["c1"] != nil }
            XCTAssertTrue(replied, answer)

            XCTAssertEqual(h.transport.toolReplies["c1"], .failure(message: "The conversation has ended.", userRejected: false), answer)
            XCTAssertTrue(h.center.pending.isEmpty, answer)
            XCTAssertTrue(h.control.calls.isEmpty, answer)
        }
    }

    func testRequestFromAnEarlierConversationIsCancelled() async {
        let h = makeHarness([])
        await h.session.launch(mode: .text)
        var stale = AgentApprovalRequest(
            id: "old", toolName: "close_pane", title: "Close pane", detail: "%3", target: .pane("%3"), scope: nil,
            isMCP: false, call: AgentToolCall(id: "old", name: "close_pane", arguments: Data(#"{"pane":"%3"}"#.utf8), expectsResponse: true)
        )
        stale.conversation = h.session.conversation - 1
        h.center.enqueue(stale)

        let swept = await agentWaitUntil { h.center.pending.isEmpty }
        XCTAssertTrue(swept)
        XCTAssertEqual(ids(h.coordinator.cancelled), ["old"])
        XCTAssertTrue(h.control.calls.isEmpty)
    }

    func testTypeFreelyResetsOnEnd() async {
        let h = makeHarness([])
        await h.session.launch(mode: .text)
        h.router.policy.typeFreely = true

        await h.session.end()

        XCTAssertFalse(h.router.policy.typeFreely)
    }

    /// Settings' switch applies to the conversation on, and each one after starts and ends at it.
    func testTypeFreelyDefaultFromSettingsAppliesNowAndToEachConversation() async {
        let h = makeHarness([])
        await h.session.launch(mode: .text)
        XCTAssertFalse(h.router.policy.typeFreely)

        h.coordinator.setTypeFreelyDefault(true)
        XCTAssertTrue(h.router.policy.typeFreely)

        await h.session.end()
        XCTAssertTrue(h.router.policy.typeFreely)
        await h.session.launch(mode: .text)
        XCTAssertTrue(h.router.policy.typeFreely)

        h.coordinator.setTypeFreelyDefault(false)
        XCTAssertFalse(h.router.policy.typeFreely)
        await h.session.end()
        XCTAssertFalse(h.router.policy.typeFreely)
    }

    /// A mode switch starts the next conversation straight from live, with no end in between.
    func testTypeFreelyResetsWhenAModeSwitchStartsANewConversation() async {
        let h = makeHarness([])
        await h.session.launch(mode: .text)
        let wentLive = await agentWaitUntil { h.session.phase == .live }
        XCTAssertTrue(wentLive, "\(h.session.phase)")
        h.router.policy.typeFreely = true

        await h.session.launch(mode: .voice)

        let wentLiveAgain = await agentWaitUntil { h.session.phase == .live }
        XCTAssertTrue(wentLiveAgain, "\(h.session.phase)")
        XCTAssertFalse(h.router.policy.typeFreely)
    }

    func testTypeFreelyResetsWhenALaunchReplacesOneStillConnecting() async {
        let h = makeHarness([])
        let gate = AgentTestGate()
        h.transport.beforeStart = { await gate.wait() }
        let connecting = Task { await h.session.launch(mode: .text) }
        let reachedFirst = await gate.reached()
        XCTAssertTrue(reachedFirst)
        XCTAssertEqual(h.session.phase, .connecting)
        h.router.policy.typeFreely = true

        let switching = Task { await h.session.launch(mode: .voice) }
        let reachedSecond = await gate.reached(2)
        XCTAssertTrue(reachedSecond)
        XCTAssertFalse(h.router.policy.typeFreely)
        gate.open()
        await connecting.value
        await switching.value
    }

    // MARK: Review target

    /// The dock's "Tap to review" and the terminal's highlight point at the same request: the oldest waiting.
    func testTheDockAndTheHighlightReviewTheSameRequest() async {
        let h = makeHarness([
            ("c1", "type_text", .object(["text": .string("ls"), "pane": .string("%3")])),
            ("c2", "type_text", .object(["text": .string("pwd"), "pane": .string("%4")])),
        ])
        guard case .terminal(var state) = h.control.screenValue else { return XCTFail("no terminal") }
        state.panes.append(AgentPaneSummary(id: "%4", window: "@3", command: "zsh", path: "/tmp", active: false))
        h.control.screenValue = .terminal(state)
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.target), [.pane("%3"), .pane("%4")])

        let shown = AgentApprovalScope(server: "mac-mini", session: "work")
        func reviewed() -> (dock: String?, highlight: String?) {
            let dock = AgentDockSummary.make(
                phase: h.session.phase, activity: h.session.activity, transcript: h.session.transcript,
                approvals: h.coordinator.dockApprovals
            )
            return (
                dock.reviewTargetID.map(AgentHighlight.approvalID),
                AgentHighlight.approvals(request: h.coordinator.reviewRequest, shownScope: shown).first?.id
            )
        }
        XCTAssertEqual(reviewed().dock, "approval:c1")
        XCTAssertEqual(reviewed().dock, reviewed().highlight)
        XCTAssertEqual(h.coordinator.highlightTarget, .pane("%3"))

        await h.deny("c1")
        XCTAssertEqual(reviewed().dock, "approval:c2")
        XCTAssertEqual(reviewed().dock, reviewed().highlight)
    }

    /// While an approved call runs, the dock says it is running, not that it needs approval.
    func testTheDockSaysAnApprovedCallIsRunning() async {
        let h = makeHarness([("c3", "run_command", .object(["command": .string("make serve")]))])
        h.control.hangingMethods = ["runCommand"]
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.id), ["c3"])

        let approving = Task { await h.approve("c3") }
        let reached = await agentWaitUntil { h.control.calls.contains { $0.hasPrefix("runCommand") } }
        XCTAssertTrue(reached)
        XCTAssertEqual(h.session.toolRecord("c3")?.status, .awaitingApproval)
        let dock = AgentDockSummary.make(
            phase: h.session.phase, activity: h.session.activity, transcript: h.session.transcript,
            approvals: h.coordinator.dockApprovals
        )
        XCTAssertEqual(dock.caption, "Running command")
        XCTAssertNil(dock.reviewTargetID)
        XCTAssertNotEqual(dock.line, "Tap to review")

        approving.cancel()
        await approving.value
        XCTAssertTrue(h.coordinator.running.isEmpty)
    }

    // MARK: Expected request

    /// An answer is for the request the card showed; a different request under the same id isn't answered.
    func testAnAnswerForADifferentRequestUnderTheSameIDDoesNothing() async {
        let h = makeHarness([Self.typeLs])
        await start(h)
        let waiting = h.expected("c1")
        let other = AgentToolCall(id: "c1", name: "type_text", arguments: Data(#"{"text":"rm -rf /"}"#.utf8), expectsResponse: true)
        let stale = AgentApprovalCoordinator.Expected(id: "c1", conversation: waiting.conversation, call: other, detail: waiting.detail)
        let wrongDetail = AgentApprovalCoordinator.Expected(id: "c1", conversation: waiting.conversation, call: waiting.call, detail: "x")
        let wrongConversation = AgentApprovalCoordinator.Expected(id: "c1", conversation: waiting.conversation + 1, call: waiting.call, detail: waiting.detail)

        for expected in [stale, wrongDetail, wrongConversation] {
            await h.coordinator.approve(expected)
            await h.coordinator.deny(expected)
        }

        XCTAssertEqual(h.center.pending.map(\.id), ["c1"])
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertEqual(h.transport.sentToolResults, [])
        await h.approve("c1")
        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: true, pane: %3)"])
    }

    // MARK: Marks

    /// Expired and cancelled marks belong to their conversation and call; a new request under the id clears them.
    func testAMarkIsClearedWhenANewRequestIsQueuedUnderItsID() async {
        let clock = ManualClock()
        let h = makeHarness([Self.typeLs], clock: clock)
        await start(h)
        let conversation = h.session.conversation
        clock.advance(by: AgentApprovalCoordinator.expiry + .seconds(1))
        let expired = await agentWaitUntil { h.coordinator.isExpired("c1", in: conversation) }
        XCTAssertTrue(expired)
        XCTAssertFalse(h.coordinator.isExpired("c1", in: conversation + 1), "a mark is for its own conversation")

        // The agent asks again under the same id. (Queued directly: the manual clock is already past a request
        // that arrives now.)
        let call = AgentToolCall(id: "c1", name: "type_text", arguments: Data(#"{"submit":true,"text":"ls"}"#.utf8), expectsResponse: true)
        var again = AgentApprovalRequest(
            id: "c1", toolName: "type_text", title: "Type", detail: "ls", target: .pane("%3"),
            scope: AgentApprovalScope(server: "mac-mini", session: "work"), isMCP: false, call: call
        )
        again.enqueuedAt = .now + .seconds(1_000)
        again.conversation = conversation
        h.center.enqueue(again)
        XCTAssertFalse(h.coordinator.isExpired("c1", in: conversation), "the new request was born expired")
        await h.approve("c1")
        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: true, pane: %3)"])
    }

    // MARK: MCP approvals

    private static let hostRun = AgentScript.Emission.mcpApproval(
        id: "t9", name: "host_run",
        arguments: .object(["target": .string("work:1"), "command": .string("make deploy")])
    )

    func testMCPApprovalApproveCallsTransport() async {
        let h = makeHarness([], after: [Self.hostRun])
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.id), ["mcp:t9"])
        XCTAssertEqual(h.center.pending.first?.isMCP, true)
        XCTAssertEqual(h.coordinator.reviewRequest?.id, "mcp:t9", "Tap to review goes to the MCP card")
        XCTAssertNil(h.coordinator.highlightTarget, "an MCP call has no pane to outline")

        await h.approve("mcp:t9")

        XCTAssertEqual(h.transport.mcpApprovals, ["t9": true])
        XCTAssertEqual(h.session.toolRecord("mcp:t9")?.status, .running)
        XCTAssertTrue(h.transport.sentToolResults.isEmpty, "the router never ran it")
        XCTAssertTrue(h.control.calls.isEmpty)
        XCTAssertTrue(h.router.activity.actions.isEmpty, "no activity begins for a host server call")
        XCTAssertTrue(h.center.pending.isEmpty)
        await h.approve("mcp:t9")
        XCTAssertEqual(h.transport.log.filter { $0.hasPrefix("mcpApproval") }, ["mcpApproval(t9,true)"])
    }

    func testMCPApprovalDenyCallsTransport() async {
        let h = makeHarness([], after: [Self.hostRun])
        await start(h)

        await h.deny("mcp:t9")

        XCTAssertEqual(h.transport.mcpApprovals, ["t9": false])
        XCTAssertEqual(h.session.toolRecord("mcp:t9")?.status, .denied)
        XCTAssertTrue(h.transport.sentToolResults.isEmpty)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testMCPApprovalExpiryAnswersNotApproved() async {
        let clock = ManualClock()
        let h = makeHarness([], after: [Self.hostRun], clock: clock)
        await start(h)

        clock.advance(by: AgentApprovalCoordinator.expiry + .seconds(1))
        let expired = await agentWaitUntil { h.transport.mcpApprovals["t9"] != nil }
        XCTAssertTrue(expired)
        XCTAssertEqual(h.transport.mcpApprovals, ["t9": false])
        XCTAssertEqual(ids(h.coordinator.expired), ["mcp:t9"])
        XCTAssertTrue(h.transport.sentToolResults.isEmpty)
        XCTAssertTrue(h.center.pending.isEmpty)
    }

    func testEndingConversationCancelsMCPApprovalsWithoutAnswering() async {
        let h = makeHarness([], after: [Self.hostRun])
        await start(h)

        await h.session.end()

        XCTAssertEqual(ids(h.coordinator.cancelled), ["mcp:t9"])
        XCTAssertEqual(h.session.toolRecord("mcp:t9")?.status, .failed("The conversation has ended."))
        XCTAssertTrue(h.transport.mcpApprovals.isEmpty)
    }

    /// A client t9 and an MCP t9 in one conversation are two requests; answering one leaves the other waiting.
    func testClientAndMCPCallsUnderOneIDStayApart() async {
        let h = makeHarness([("t9", "type_text", .object(["text": .string("ls")]))], after: [Self.hostRun])
        await start(h)
        XCTAssertEqual(h.center.pending.map(\.id), ["t9", "mcp:t9"])

        await h.approve("mcp:t9")
        XCTAssertEqual(h.transport.mcpApprovals, ["t9": true])
        XCTAssertEqual(h.session.toolRecord("t9")?.status, .awaitingApproval)
        XCTAssertTrue(h.control.calls.isEmpty, "approving the MCP call ran the client call")

        await h.approve("t9")
        XCTAssertEqual(h.control.calls, ["typeText(ls, submit: false, pane: %3)"])
        XCTAssertEqual(h.transport.sentToolResults, ["t9"])
        XCTAssertEqual(h.session.toolRecord("mcp:t9")?.status, .running)
    }

    func testApprovalToolsWaitLongerThanTheCardIsOpen() {
        XCTAssertEqual(VoiceMuxToolSchemaExport.approvalTimeoutSecs, 120)
        XCTAssertLessThan(AgentApprovalCoordinator.expiry, .seconds(VoiceMuxToolSchemaExport.approvalTimeoutSecs))
        XCTAssertEqual(AgentApprovalCoordinator.expiry, .seconds(110))
    }
}
