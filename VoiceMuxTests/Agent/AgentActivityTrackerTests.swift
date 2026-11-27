import XCTest
@testable import VoiceMux

@MainActor
final class AgentActivityTrackerTests: XCTestCase {
    private static let state = AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true),
            AgentWindowSummary(id: "@2", index: 1, name: "logs", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [
            AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true),
            AgentPaneSummary(id: "%7", window: "@2", command: "tail", path: "/var/log", active: false),
        ]
    )

    private func arguments(_ json: String = "{}") -> AgentToolArguments {
        try! AgentToolArguments(Data(json.utf8))
    }

    private func target(
        _ session: String = "work", server: String? = "mac-mini", window: String? = nil, pane: String? = nil,
        index: Int? = nil, name: String? = nil
    ) -> AgentActionTarget {
        AgentActionTarget(
            server: server, session: session, window: window, pane: pane, paneCommand: nil, panePath: nil,
            windowIndex: index, windowName: name)
    }

    // MARK: Verbs

    func testVerbTable() {
        let expected: [String: String?] = [
            "list_servers": nil,
            "list_sessions": nil,
            "get_screen_state": nil,
            "read_pane": "reading",
            "list_agents": nil,
            "get_settings": nil,
            "open_session": "focused",
            "switch_session": "focused",
            "focus_window": "focused",
            "focus_pane": "focused",
            "zoom_pane": "zoomed",
            "go_home": nil,
            "open_herdr_workspace": "focused",
            "type_text": "typing",
            "send_keys": "typing",
            "run_command": "running",
            "new_window": "new window",
            "split_pane": "split",
            "rename_window": "renamed",
            "run_shortcut": "running",
            "update_settings": nil,
            "close_pane": "closing",
            "close_window": "closing",
            "kill_session": "ending session",
            "disconnect": nil,
            "tmux": "running",
        ]
        let catalog = VoiceMuxToolCatalog.all(fullControl: true).map(\.name)
        XCTAssertEqual(Set(catalog), Set(expected.keys), "the table covers exactly the catalog")
        for tool in catalog {
            let zoomed = tool == "zoom_pane" ? arguments(#"{"zoomed":true}"#) : arguments()
            XCTAssertEqual(AgentActionVerb.verb(for: tool, arguments: zoomed), expected[tool] ?? nil, tool)
        }
        XCTAssertEqual(AgentActionVerb.verb(for: "zoom_pane", arguments: arguments(#"{"zoomed":false}"#)), "unzoomed")
        XCTAssertNil(AgentActionVerb.verb(for: "zoom_pane", arguments: arguments()), "no zoom without its argument")
        XCTAssertNil(AgentActionVerb.verb(for: "no_such_tool", arguments: arguments()))
    }

    // MARK: Tracker

    func testBeginAddsARunningActionAndEndRecordsItsOutcome() {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "c1", tool: "read_pane", verb: "reading", target: target(pane: "%3"))
        XCTAssertEqual(tracker.actions.map(\.id), ["c1"])
        XCTAssertEqual(tracker.actions.first?.verb, "reading")
        XCTAssertNil(tracker.actions.first?.endedAt)
        XCTAssertNil(tracker.actions.first?.outcome)

        tracker.end(callID: "c1", succeeded: true)
        XCTAssertNotNil(tracker.actions.first?.endedAt)
        XCTAssertEqual(tracker.actions.first?.outcome, .succeeded)

        tracker.begin(callID: "c2", tool: "close_pane", verb: "closing", target: target(pane: "%3"))
        tracker.end(callID: "c2", succeeded: false)
        XCTAssertEqual(tracker.actions.last?.outcome, .failed)
    }

    func testEndOfAnUnknownCallChangesNothing() {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "c1", tool: "read_pane", verb: "reading", target: target())
        tracker.end(callID: "other", succeeded: true)
        XCTAssertNil(tracker.actions.first?.endedAt)
    }

    func testAReusedCallIDEndsOnlyTheRunningAction() {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "c1", tool: "read_pane", verb: "reading", target: target())
        tracker.end(callID: "c1", succeeded: false)
        tracker.begin(callID: "c1", tool: "read_pane", verb: "reading", target: target())
        tracker.end(callID: "c1", succeeded: true)
        XCTAssertEqual(tracker.actions.map(\.outcome), [.succeeded], "the reused id replaced the earlier action")
    }

    func testKeepsTheLastTwenty() {
        let tracker = AgentActivityTracker()
        for index in 0..<25 {
            tracker.begin(callID: "c\(index)", tool: "read_pane", verb: "reading", target: target())
            tracker.end(callID: "c\(index)", succeeded: true)
        }
        XCTAssertEqual(tracker.actions.count, AgentActivityTracker.capacity)
        XCTAssertEqual(tracker.actions.first?.id, "c5")
        XCTAssertEqual(tracker.actions.last?.id, "c24")
    }

    func testARunningActionOutlastsFinishedOnesWhenTrimmed() {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "long", tool: "run_command", verb: "running", target: target())
        for index in 0..<25 {
            tracker.begin(callID: "c\(index)", tool: "read_pane", verb: "reading", target: target())
            tracker.end(callID: "c\(index)", succeeded: true)
        }
        XCTAssertEqual(tracker.actions.count, AgentActivityTracker.capacity)
        XCTAssertEqual(tracker.actions.first?.id, "long")
    }

    // MARK: Details

    func testDetailNamesWhatTheCallRunsButNeverTypedText() {
        XCTAssertEqual(AgentActionVerb.detail(for: "run_command", arguments: arguments(#"{"command":" git status "}"#)), "git status")
        XCTAssertEqual(AgentActionVerb.detail(for: "run_shortcut", arguments: arguments(#"{"name":"deploy"}"#)), "deploy")
        XCTAssertEqual(AgentActionVerb.detail(for: "new_window", arguments: arguments(#"{"name":"tests"}"#)), "tests")
        XCTAssertEqual(AgentActionVerb.detail(for: "rename_window", arguments: arguments(#"{"window":"1","name":"api"}"#)), "api")
        XCTAssertEqual(AgentActionVerb.detail(for: "tmux", arguments: arguments(#"{"args":["list-windows","-a"]}"#)), "list-windows -a")
        XCTAssertNil(AgentActionVerb.detail(for: "type_text", arguments: arguments(#"{"text":"hunter2"}"#)))
        XCTAssertNil(AgentActionVerb.detail(for: "new_window", arguments: arguments()))
        XCTAssertNil(AgentActionVerb.detail(for: "new_window", arguments: arguments(#"{"name":"  "}"#)))
    }

    func testALongDetailIsCutShortOnlyWhenShortened() throws {
        let command = String(repeating: "x", count: 100)
        let detail = try XCTUnwrap(AgentActionVerb.detail(for: "run_command", arguments: arguments(#"{"command":"\#(command)"}"#)))
        XCTAssertEqual(detail, command, "the detail was cut before it could be redacted")
        let short = AgentActionVerb.shortened(detail)
        XCTAssertEqual(short.count, AgentActionVerb.detailLimit)
        XCTAssertTrue(short.hasSuffix("\u{2026}"))
        XCTAssertEqual(AgentActionVerb.shortened("git status"), "git status")
    }

    func testAnEndIsPublishedOnceWithItsOutcome() {
        let tracker = AgentActivityTracker()
        tracker.begin(callID: "c1", tool: "read_pane", verb: "reading", target: target(pane: "%3"))
        var published: [[AgentAction]] = []
        let observation = tracker.$actions.dropFirst().sink { published.append($0) }
        tracker.end(callID: "c1", succeeded: false)
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published.first?.first?.outcome, .failed)
        observation.cancel()
    }

    // MARK: Targets

    func testPaneToolsResolveTheFocusedPaneAndItsWindow() {
        let screen = AgentScreenState.terminal(Self.state)
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "read_pane", arguments: arguments(), on: screen),
            AgentActionTarget(
                server: "mac-mini", session: "work", window: "@1", pane: "%3", paneCommand: "zsh", panePath: "/tmp",
                windowIndex: 0, windowName: "shell"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "run_command", arguments: arguments(#"{"command":"ls","pane":"%7"}"#), on: screen),
            AgentActionTarget(
                server: "mac-mini", session: "work", window: "@2", pane: "%7", paneCommand: "tail", panePath: "/var/log",
                windowIndex: 1, windowName: "logs"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "zoom_pane", arguments: arguments(#"{"zoomed":true}"#), on: screen)?.pane, "%3")
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "close_pane", arguments: arguments(#"{"pane":"%7"}"#), on: screen)?.window, "@2")
    }

    func testAPaneNotOnScreenKeepsItsIDWithoutDetails() {
        let screen = AgentScreenState.terminal(Self.state)
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "read_pane", arguments: arguments(#"{"pane":"%99"}"#), on: screen),
            AgentActionTarget(server: "mac-mini", session: "work", window: nil, pane: "%99", paneCommand: nil, panePath: nil))
    }

    func testOpenSessionTargetsTheServerItNamesNotTheOneShown() {
        let screen = AgentScreenState.terminal(Self.state)
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "open_session", arguments: arguments(#"{"server":"build-box","session":"main"}"#), on: screen),
            target("main", server: "build-box"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "open_session", arguments: arguments(#"{"server":"build-box","session":"main"}"#), on: .home),
            target("main", server: "build-box"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "switch_session", arguments: arguments(#"{"session":"main"}"#), on: screen),
            target("main"), "switch_session stays on the shown server")
    }

    func testOpenSessionChipJumpsToTheNamedServer() async throws {
        let fake = FakeVoiceMuxAppControl()
        fake.screenValue = .terminal(Self.state)
        let named = try XCTUnwrap(AgentActionTarget.resolve(
            tool: "open_session", arguments: arguments(#"{"server":"build-box","session":"main"}"#), on: fake.screenValue))
        let action = AgentAction(id: "a1", tool: "open_session", verb: "focused", target: named, startedAt: ContinuousClock.now)
        guard case .terminal(let shown) = fake.screenValue else { return XCTFail("not on a terminal") }
        await AgentOffscreenActivity.show(AgentOffscreenActivity(action: action, shown: shown), control: fake)
        XCTAssertEqual(fake.calls, ["openSession(build-box, main)"])
    }

    func testWindowToolsResolveTheWindowID() {
        let screen = AgentScreenState.terminal(Self.state)
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "focus_window", arguments: arguments(#"{"window":"logs"}"#), on: screen),
            target(window: "@2", index: 1, name: "logs"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "close_window", arguments: arguments(#"{"window":"1"}"#), on: screen),
            target(window: "@2", index: 1, name: "logs"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "rename_window", arguments: arguments(#"{"window":"@1","name":"x"}"#), on: screen),
            target(window: "@1", index: 0, name: "shell"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "focus_window", arguments: arguments(#"{"window":"nope"}"#), on: screen),
            target(), "a window that can't be found leaves the session")
    }

    func testSessionToolsResolveTheirSession() {
        let screen = AgentScreenState.terminal(Self.state)
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "kill_session", arguments: arguments(#"{"session":"logs"}"#), on: screen),
            target("logs"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "kill_session", arguments: arguments(#"{"session":"logs"}"#), on: .home),
            target("logs", server: nil), "on Home no server is on screen")
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "switch_session", arguments: arguments(#"{"session":"build"}"#), on: screen),
            target("build"))
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "new_window", arguments: arguments(), on: screen), target())
        XCTAssertEqual(
            AgentActionTarget.resolve(tool: "tmux", arguments: arguments(#"{"args":["ls"]}"#), on: screen), target())
    }

    func testNothingResolvesOnHomeForTerminalTools() {
        XCTAssertNil(AgentActionTarget.resolve(tool: "read_pane", arguments: arguments(), on: .home))
        XCTAssertNil(AgentActionTarget.resolve(tool: "new_window", arguments: arguments(), on: .home))
    }
}
