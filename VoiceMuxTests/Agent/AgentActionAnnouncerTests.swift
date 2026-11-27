import XCTest
@testable import VoiceMux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

@MainActor
final class AgentActionAnnouncerTests: XCTestCase {
    @MainActor private final class Harness {
        let tracker = AgentActivityTracker()
        let clock = ManualClock()
        var voiceOver = true
        var posts: [String] = []
        private(set) var announcer: AgentActionAnnouncer!

        init() {
            announcer = AgentActionAnnouncer(
                tracker: tracker,
                post: { [unowned self] in self.posts.append($0) },
                clock: clock,
                isVoiceOverRunning: { [unowned self] in self.voiceOver }
            )
        }

        /// Runs `tool` from start to end, as the router reports a call.
        func run(
            _ id: String, _ tool: String = "read_pane", verb: String = "reading", detail: String? = nil,
            target: AgentActionTarget = pane("%3"), succeeded: Bool = true
        ) {
            tracker.begin(callID: id, tool: tool, verb: verb, target: target, detail: detail)
            tracker.end(callID: id, succeeded: succeeded)
        }
    }

    private static func pane(_ id: String, window: String? = nil, index: Int? = nil, name: String? = nil) -> AgentActionTarget {
        AgentActionTarget(
            server: "mac-mini", session: "work", window: window, pane: id, paneCommand: nil, panePath: nil,
            windowIndex: index, windowName: name)
    }

    private static func window(_ id: String?, index: Int? = nil, name: String? = nil) -> AgentActionTarget {
        AgentActionTarget(
            server: "mac-mini", session: "work", window: id, pane: nil, paneCommand: nil, panePath: nil,
            windowIndex: index, windowName: name)
    }

    private func action(
        _ tool: String, verb: String = "", detail: String? = nil, target: AgentActionTarget,
        outcome: AgentAction.Outcome = .succeeded
    ) -> AgentAction {
        AgentAction(
            id: "c", tool: tool, verb: verb, target: target, startedAt: .now, endedAt: .now, outcome: outcome,
            detail: detail)
    }

    /// Fails unless `condition` holds within a second.
    private func waitFor(
        _ condition: @MainActor () -> Bool, _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let met = await agentWaitUntil(condition)
        XCTAssertTrue(met, message(), file: file, line: line)
    }

    /// Gives the announcer's flush a moment to run, for checks that nothing was said.
    private func pause() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    private static let burst = "Agent did 4 things. Open the conversation to see them."

    // MARK: Phrases

    func testPhrases() {
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action(
                "run_command", detail: "git status", target: Self.pane("%3", window: "@2", index: 2, name: "server"))),
            "Agent ran git status in window 2")
        XCTAssertEqual(AgentActionPhrase.pastTense(action("read_pane", target: Self.pane("%3"))), "Agent read pane %3")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("new_window", detail: "tests", target: Self.window(nil))),
            "Agent opened window tests")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("close_window", target: Self.window("@2", index: 2, name: "server"))),
            "Agent closed window 2:server")
    }

    func testPhrasesForEveryReportedTool() {
        let inWindow = Self.pane("%3", window: "@2", index: 2, name: "server")
        let cases: [(AgentAction, String)] = [
            (action("read_pane", target: inWindow), "Agent read pane %3 in window 2"),
            (action("type_text", detail: "secret", target: inWindow), "Agent typed in window 2"),
            (action("send_keys", target: Self.pane("%3")), "Agent sent keys in pane %3"),
            (action("run_shortcut", detail: "deploy", target: inWindow), "Agent ran shortcut deploy in window 2"),
            (action("tmux", detail: "list-windows -a", target: Self.window(nil)), "Agent ran tmux list-windows -a"),
            (action("split_pane", target: inWindow), "Agent split pane %3 in window 2"),
            (action("zoom_pane", verb: "zoomed", target: inWindow), "Agent zoomed pane %3 in window 2"),
            (action("zoom_pane", verb: "unzoomed", target: inWindow), "Agent unzoomed pane %3 in window 2"),
            (action("focus_pane", target: inWindow), "Agent focused pane %3 in window 2"),
            (action("close_pane", target: inWindow), "Agent closed pane %3 in window 2"),
            (action("focus_window", target: Self.window("@2", index: 2, name: "server")), "Agent focused window 2:server"),
            (action("rename_window", detail: "api", target: Self.window("@2", index: 2, name: "server")),
             "Agent renamed window 2:server to api"),
            (action("new_window", target: Self.window(nil)), "Agent opened a window"),
            (action("switch_session", target: Self.window(nil)), "Agent switched to session work"),
            (action("open_session", target: Self.window(nil)), "Agent opened session work"),
            (action("open_herdr_workspace", target: Self.window(nil)), "Agent opened workspace work"),
            (action("kill_session", target: Self.window(nil)), "Agent ended session work"),
        ]
        for (action, phrase) in cases {
            XCTAssertEqual(AgentActionPhrase.pastTense(action), phrase, action.tool)
        }
    }

    func testAWindowWithoutAnIndexGoesByItsName() {
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("close_window", target: Self.window("@2", name: "server"))),
            "Agent closed window server")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("read_pane", target: Self.pane("%3", window: "@2", name: "server"))),
            "Agent read pane %3 in window server")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("close_window", target: Self.window("@2"))),
            "Agent closed a window", "a window the screen didn't list is never spoken by its tmux id")
    }

    func testPlaceNeverSpeaksARawWindowIdAndFallsBackToPaneThenSession() {
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "ls", target: Self.pane("%3", window: "@9", index: 2))),
            "Agent ran ls in window 2")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "ls", target: Self.pane("%3", window: "@9", name: "logs"))),
            "Agent ran ls in window logs")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "ls", target: Self.pane("%3", window: "@9"))),
            "Agent ran ls in pane %3")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("type_text", target: Self.window("@9"))),
            "Agent typed in session work")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "ls", target: Self.window(nil))),
            "Agent ran ls in session work")
    }

    func testFailedActionAnnouncesFailure() async {
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "make test", target: Self.window(nil), outcome: .failed)),
            "Agent couldn't run make test in session work")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action("run_command", detail: "make test", target: Self.pane("%3"), outcome: .failed)),
            "Agent couldn't run make test in pane %3")
        XCTAssertEqual(
            AgentActionPhrase.pastTense(action(
                "close_window", target: Self.window("@2", index: 2, name: "server"), outcome: .failed)),
            "Agent couldn't close window 2:server")

        let h = Harness()
        h.run("f1", "run_command", verb: "running", detail: "make test", target: Self.pane("%3", window: "@9"), succeeded: false)
        await waitFor({ h.posts == ["Agent couldn't run make test in pane %3"] }, "\(h.posts)")
    }

    // MARK: Announcing

    func testAnnouncesWhenAnActionEndsNotWhenItBegins() async {
        let h = Harness()
        h.tracker.begin(callID: "r1", tool: "read_pane", verb: "reading", target: Self.pane("%3"))
        await pause()
        XCTAssertEqual(h.posts, [], "announced before it ran")
        h.tracker.end(callID: "r1", succeeded: true)
        await waitFor({ h.posts == ["Agent read pane %3"] }, "\(h.posts)")
        await pause()
        XCTAssertEqual(h.posts.count, 1, "announced twice")
    }

    func testCoalescesBurstWithinTwoSeconds() async {
        let h = Harness()
        for id in ["a", "b", "c", "d"] { h.run(id) }
        await waitFor({ h.posts == [Self.burst] }, "\(h.posts)")
    }

    func testAtMostOneAnnouncementEveryTwoSeconds() async {
        let h = Harness()
        h.run("first")
        await waitFor({ h.posts == ["Agent read pane %3"] }, "\(h.posts)")

        for id in ["a", "b", "c", "d"] { h.run(id) }
        h.clock.advance(by: .milliseconds(1900))
        await pause()
        XCTAssertEqual(h.posts.count, 1, "spoke again within two seconds")

        h.clock.advance(by: .milliseconds(100))
        await waitFor({ h.posts.last == Self.burst }, "\(h.posts)")

        // One action alone after the wait is said as itself.
        h.run("e", "close_pane", verb: "closing", target: Self.pane("%5"))
        await pause()
        XCTAssertEqual(h.posts.count, 2)
        h.clock.advance(by: .seconds(2))
        await waitFor({ h.posts.last == "Agent closed pane %5" }, "\(h.posts)")
    }

    func testSilentWhenVoiceOverOff() async {
        let h = Harness()
        h.voiceOver = false
        for id in ["a", "b"] { h.run(id) }
        await pause()
        h.clock.advance(by: .seconds(5))
        await pause()
        XCTAssertEqual(h.posts, [])

        // Turned on later, it speaks of what happens from then, not of what it missed.
        h.voiceOver = true
        h.run("c", "close_pane", verb: "closing", target: Self.pane("%5"))
        await waitFor({ h.posts == ["Agent closed pane %5"] }, "\(h.posts)")
    }

    func testActionsThatEndedBeforeItStartedAreNotAnnounced() async {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "old", tool: "read_pane", verb: "reading", target: Self.pane("%3"))
        tracker.end(callID: "old", succeeded: true)
        var posts: [String] = []
        let announcer = AgentActionAnnouncer(
            tracker: tracker, post: { posts.append($0) }, clock: ManualClock(), isVoiceOverRunning: { true })
        await pause()
        XCTAssertEqual(posts, [])
        withExtendedLifetime(announcer) {}
    }

    func testARestartedCallIsAnnouncedAgain() async {
        let h = Harness()
        h.run("r")
        await waitFor({ h.posts.count == 1 })
        h.clock.advance(by: .seconds(2))
        await pause()
        h.run("r", "close_pane", verb: "closing", target: Self.pane("%5"))
        await waitFor({ h.posts.last == "Agent closed pane %5" }, "\(h.posts)")
    }

    /// Plan 08 announces the request itself; the action is said only once the approved call runs.
    func testAPendingApprovalIsNotAnnouncedUntilItRuns() async {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = .terminal(AgentTerminalState(
            server: "mac-mini", session: "work", backend: .tmux,
            windows: [AgentWindowSummary(id: "@2", index: 2, name: "server", active: true)],
            focusedWindow: "@2", focusedPane: "%3",
            panes: [AgentPaneSummary(id: "%3", window: "@2", command: "zsh", path: "/tmp", active: true)]
        ))
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: AgentApprovalCenter(),
            redactor: IdentityRedactor())
        var posts: [String] = []
        let announcer = AgentActionAnnouncer(
            tracker: router.activity, post: { posts.append($0) }, clock: ManualClock(), isVoiceOverRunning: { true })

        let call = AgentToolCall(id: "a1", name: "run_command", arguments: Data(#"{"command":"git status"}"#.utf8), expectsResponse: true)
        let reply = await router.handle(call)
        XCTAssertEqual(reply, .pending)
        await pause()
        XCTAssertEqual(posts, [], "announced while it waited for approval")

        _ = await router.resolveApproval(id: "a1", approved: true)
        await waitFor({ posts == ["Agent ran git status in window 2"] }, "\(posts)")
        withExtendedLifetime(announcer) {}
    }
}
