import XCTest
@testable import Remux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

@MainActor
final class AgentHighlightModelTests: XCTestCase {
    /// Session `init` on screen, window 1 (`@1`) focused, window 2 (`@2`) behind it.
    private static let initScreen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "init", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 1, name: "shell", active: true),
            AgentWindowSummary(id: "@2", index: 2, name: "server", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [
            AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true),
            AgentPaneSummary(id: "%5", window: "@1", command: "vim", path: "/tmp", active: false),
            AgentPaneSummary(id: "%7", window: "@2", command: "make", path: "/tmp", active: true),
        ]
    ))

    @MainActor private final class Harness {
        let tracker = AgentActivityTracker()
        let clock = ManualClock()
        var screen: AgentScreenState = AgentHighlightModelTests.initScreen
        let session: AgentSession
        let center: AgentApprovalCenter
        let coordinator: AgentApprovalCoordinator
        let control: FakeRemuxAppControl
        private(set) var model: AgentHighlightModel!

        init(calls: [(id: String, name: String, arguments: JSONValue)], linger: Duration) {
            let script = AgentScript(steps: [
                .init(on: .start, emit: [.phase(.live)]),
                .init(on: .text, match: "go", emit: calls.map { .toolCall(id: $0.id, name: $0.name, arguments: $0.arguments) }),
            ])
            let (session, _) = makeSession(script: script)
            control = FakeRemuxAppControl()
            control.screenValue = AgentHighlightModelTests.initScreen
            center = AgentApprovalCenter()
            let router = RemuxToolRouter(control: control, policy: AgentApprovalPolicy(), approvals: center, redactor: IdentityRedactor())
            session.toolHandler = { await router.handle($0) }
            coordinator = AgentApprovalCoordinator(center: center, router: router, session: session, clock: clock)
            self.session = session
            model = AgentHighlightModel(
                tracker: tracker, approvals: coordinator, screen: { [unowned self] in self.screen },
                clock: clock, linger: linger
            )
        }

        func start() async {
            await session.launch(mode: .text)
            _ = await agentWaitUntil { self.session.phase == .live }
            await session.send("go")
        }

        func begin(_ id: String, _ tool: String, verb: String = "reading", _ target: AgentActionTarget) {
            tracker.begin(callID: id, tool: tool, verb: verb, target: target)
        }
    }

    private func harness(
        calls: [(id: String, name: String, arguments: JSONValue)] = [],
        linger: Duration = .seconds(1)
    ) -> Harness {
        Harness(calls: calls, linger: linger)
    }

    private static func pane(
        _ id: String, window: String = "@1", session: String = "init", server: String = "mac-mini"
    ) -> AgentActionTarget {
        AgentActionTarget(server: server, session: session, window: window, pane: id, paneCommand: nil, panePath: nil)
    }

    private static func window(_ id: String?, session: String = "init", server: String = "mac-mini") -> AgentActionTarget {
        AgentActionTarget(server: server, session: session, window: id, pane: nil, paneCommand: nil, panePath: nil)
    }

    /// Lets the model's timers see a clock the test just moved, then reports whether `id` is highlighted.
    private func settles(_ h: Harness, showing ids: [String]) async -> Bool {
        await agentWaitUntil { h.model.highlights.map(\.id) == ids }
    }

    /// Gives the model's timers a moment to act on the clock, for checks that something did not change.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    func testFastActionStillVisibleForMinimum() async {
        let h = harness(linger: .zero)
        h.begin("a1", "read_pane", Self.pane("%3"))
        h.clock.advance(by: .milliseconds(20))
        h.tracker.end(callID: "a1", succeeded: true)
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"], "a 20 ms read is still outlined when it ends")

        h.clock.advance(by: .milliseconds(500))
        await pause()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"], "outlined until 0.6 s after it started")

        h.clock.advance(by: .milliseconds(100))
        let gone = await settles(h, showing: [])
        XCTAssertTrue(gone, "gone once 0.6 s have passed")
    }

    func testLingersAfterEnd() async {
        let h = harness()
        h.begin("a1", "run_command", verb: "running", Self.pane("%3"))
        h.clock.advance(by: .seconds(5))
        await pause()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"], "outlined for as long as it runs")

        h.tracker.end(callID: "a1", succeeded: true)
        h.clock.advance(by: .milliseconds(900))
        await pause()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"], "still outlined 0.9 s after it ended")

        h.clock.advance(by: .milliseconds(100))
        let gone = await settles(h, showing: [])
        XCTAssertTrue(gone, "gone 1 s after it ended")
    }

    func testAFailedActionLingersToo() async {
        let h = harness()
        h.begin("a1", "run_command", verb: "running", Self.pane("%3"))
        h.tracker.end(callID: "a1", succeeded: false)
        h.clock.advance(by: .milliseconds(900))
        await pause()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"])
        h.clock.advance(by: .milliseconds(100))
        let gone = await settles(h, showing: [])
        XCTAssertTrue(gone)
    }

    func testConcurrentActionsHighlightEachPane() {
        let h = harness()
        h.begin("a1", "read_pane", Self.pane("%3"))
        h.begin("a2", "run_command", verb: "running", Self.pane("%5"))
        h.begin("a3", "type_text", verb: "typing", Self.pane("%3"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1", "action:a2", "action:a3"])
        XCTAssertEqual(h.model.highlights.map(\.target), [.pane("%3"), .pane("%5"), .pane("%3")])
        XCTAssertEqual(h.model.highlights.map(\.verb), ["reading", "running", "typing"])
        XCTAssertEqual(h.model.highlights.map(\.style), [.action, .action, .action])
        XCTAssertEqual(h.model.highlights.map(\.label), ["reading", "running", "typing"])
        XCTAssertEqual(h.model.highlights.map(\.session), ["init", "init", "init"])
    }

    func testApprovalWinsOverActionOnSameTarget() async {
        let h = harness(calls: [("c1", "type_text", .object(["text": .string("ls")]))])
        await h.start()
        XCTAssertEqual(h.model.highlights.map(\.id), ["approval:c1"])

        h.begin("a1", "read_pane", Self.pane("%3"))
        h.begin("a2", "read_pane", Self.pane("%5"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["approval:c1", "action:a2"], "the approval outlines %3, not the read")
        let approval = h.model.highlights[0]
        XCTAssertEqual(approval.style, .approval)
        XCTAssertEqual(approval.label, AgentHighlight.approvalLabel)
        XCTAssertEqual(approval.verb, AgentHighlight.approvalLabel)
        XCTAssertEqual(approval.target, .pane("%3"))

        await h.coordinator.deny(AgentApprovalCoordinator.Expected(h.center.pending[0]))
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1", "action:a2"], "the read shows once the approval goes")
    }

    func testAnApprovalAndAnActionForTheSameCallNeverCollide() async {
        let h = harness(calls: [("c1", "type_text", .object(["text": .string("ls")]))])
        await h.start()
        h.begin("c1", "read_pane", Self.pane("%5"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["approval:c1", "action:c1"])
        XCTAssertEqual(Set(h.model.highlights.map(\.id)).count, 2)
    }

    func testApprovalsFollowTheShownSession() async {
        let h = harness(calls: [("c1", "type_text", .object(["text": .string("ls")]))])
        await h.start()
        XCTAssertEqual(h.model.highlights.map(\.id), ["approval:c1"])

        h.screen = .home
        h.model.screenChanged()
        XCTAssertEqual(h.model.highlights, [], "nothing is outlined on Home")

        h.screen = Self.initScreen
        h.model.screenChanged()
        XCTAssertEqual(h.model.highlights.map(\.id), ["approval:c1"])
    }

    func testStructuralToolsGetAnimation() {
        let h = harness()
        h.begin("a1", "new_window", verb: "new window", Self.window(nil))
        h.begin("a2", "focus_window", verb: "focused", Self.window("@1"))
        h.begin("a3", "rename_window", verb: "renamed", Self.window("@1"))
        h.begin("a4", "split_pane", verb: "split", Self.pane("%3"))
        h.begin("a5", "zoom_pane", verb: "zoomed", Self.pane("%5"))
        h.begin("a6", "read_pane", verb: "reading", Self.pane("%3"))
        h.begin("a7", "close_window", verb: "closing", Self.window("@1"))
        XCTAssertEqual(
            h.model.highlights.map(\.animation),
            [.tabPulse, .tabPulse, .tabPulse, .paneFlash, .paneFlash, .none, .none]
        )
        XCTAssertEqual(
            h.model.highlights.map(\.target),
            [nil, .window("@1"), .window("@1"), .pane("%3"), .pane("%5"), .pane("%3"), .window("@1")],
            "a session-wide action outlines nothing of its own"
        )
    }

    func testTypingFlagForTypeTextAndSendKeys() {
        let h = harness()
        h.begin("a1", "type_text", verb: "typing", Self.pane("%3"))
        h.begin("a2", "send_keys", verb: "typing", Self.pane("%5"))
        h.begin("a3", "run_command", verb: "running", Self.pane("%3"))
        h.begin("a4", "read_pane", verb: "reading", Self.pane("%5"))
        XCTAssertEqual(h.model.highlights.map(\.isTyping), [true, true, false, false])
    }

    func testOffscreenTargetShowsChipNotOutline() {
        let h = harness()
        h.begin("a1", "read_pane", Self.pane("%4", window: "@9", session: "logs"))
        XCTAssertEqual(h.model.highlights, [], "a pane in another session is never outlined here")
        let chip = h.model.offscreen(shownSession: "init", shownWindow: "1")
        XCTAssertEqual(chip?.id, "action:a1")
        XCTAssertEqual(chip?.target, .pane("%4"))
        XCTAssertEqual(chip?.session, "logs")
        XCTAssertEqual(chip?.verb, "reading")
    }

    func testOffscreenWindowInTheShownSessionShowsChipNotOutline() {
        let h = harness()
        h.begin("a1", "read_pane", Self.pane("%7", window: "@2"))
        XCTAssertEqual(h.model.highlights, [], "a pane in a window behind the shown one is not outlined")
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a1")
        XCTAssertNil(h.model.offscreen(shownSession: "init", shownWindow: "2"), "window 2 is @2: on screen there")

        h.begin("a2", "read_pane", Self.pane("%3", window: "@1"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a2"])
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a1", "only the off-screen one")
    }

    func testASameNamedSessionOnAnotherServerShowsChipNotOutline() {
        let h = harness()
        guard case .terminal(var state) = Self.initScreen else { return XCTFail("no terminal") }
        state.server = "build-box"
        h.screen = .terminal(state)
        h.model.screenChanged()

        // Started on mac-mini's `init`, %3 in @1; build-box's `init` has its own %3 in its own @1.
        h.begin("a1", "read_pane", Self.pane("%3"))
        XCTAssertEqual(h.model.highlights, [], "never outlined on the other server's pane with the same id")
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a1")

        h.begin("a2", "read_pane", Self.pane("%3", server: "build-box"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a2"])

        h.screen = Self.initScreen
        h.model.screenChanged()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"], "back on mac-mini, its action is outlined")
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a2")
    }

    func testOffscreenIsTheNewestOffscreenAction() {
        let h = harness()
        h.begin("a1", "read_pane", Self.pane("%4", window: "@9", session: "logs"))
        h.begin("a2", "run_command", verb: "running", Self.pane("%8", window: "@9", session: "logs"))
        h.begin("a3", "read_pane", Self.pane("%3"))
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a2")
        XCTAssertEqual(h.model.offscreen(shownSession: "logs", shownWindow: nil)?.id, "action:a3")
    }

    func testAnActionMovesOnScreenWhenItsWindowIsShown() {
        let h = harness()
        h.begin("a1", "read_pane", Self.pane("%7", window: "@2"))
        XCTAssertEqual(h.model.highlights, [])

        guard case .terminal(var state) = Self.initScreen else { return XCTFail("no terminal") }
        state.focusedWindow = "@2"
        h.screen = .terminal(state)
        h.model.screenChanged()
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"])
    }

    func testASessionWideActionIsShownInItsSession() {
        let h = harness()
        h.begin("a1", "new_window", verb: "new window", Self.window(nil))
        h.begin("a2", "kill_session", verb: "ending session", Self.window(nil, session: "logs"))
        XCTAssertEqual(h.model.highlights.map(\.id), ["action:a1"])
        XCTAssertEqual(h.model.offscreen(shownSession: "init", shownWindow: "1")?.id, "action:a2")
    }

    func testARestartedCallIsTimedAfresh() async {
        let h = harness(linger: .zero)
        h.begin("a1", "read_pane", Self.pane("%3"))
        h.tracker.end(callID: "a1", succeeded: true)
        h.clock.advance(by: .milliseconds(500))
        await pause()
        h.begin("a1", "read_pane", Self.pane("%5"))
        h.clock.advance(by: .milliseconds(200))
        await pause()
        XCTAssertEqual(h.model.highlights.map(\.target), [.pane("%5")], "the new call runs, so it stays")
    }

    func testLingerFromTheEnvironment() {
        XCTAssertEqual(AgentHighlightModel.linger(environment: [:]), .seconds(1))
        XCTAssertEqual(
            AgentHighlightModel.linger(environment: ["REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS": "5000"]),
            .milliseconds(5000)
        )
        XCTAssertEqual(
            AgentHighlightModel.linger(environment: ["REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS": "soon"]),
            .seconds(1)
        )
        XCTAssertEqual(
            AgentHighlightModel.linger(environment: ["REMUX_UI_TEST_AGENT_HIGHLIGHT_LINGER_MS": "-5"]),
            .seconds(1)
        )
    }
}
