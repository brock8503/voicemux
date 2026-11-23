import XCTest
@testable import Remux

/// Replaces the word SECRET so tests can see that output went through the redactor.
private struct MarkingRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text.replacingOccurrences(of: "SECRET", with: "[redacted]") }
}

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

private struct SomeError: LocalizedError {
    var errorDescription: String? { "The pipe broke." }
}

@MainActor
final class RemuxToolRouterTests: XCTestCase {
    private static let tmuxScreen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true)],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true)]
    ))

    private func makeRouter(
        policy: AgentApprovalPolicy = AgentApprovalPolicy(),
        redactor: any AgentOutputRedacting = IdentityRedactor(),
        timeouts: AgentToolTimeouts = AgentToolTimeouts()
    ) -> (RemuxToolRouter, FakeRemuxAppControl, AgentApprovalCenter) {
        let control = FakeRemuxAppControl()
        control.screenValue = Self.tmuxScreen
        let approvals = AgentApprovalCenter()
        let router = RemuxToolRouter(control: control, policy: policy, approvals: approvals, redactor: redactor, timeouts: timeouts)
        return (router, control, approvals)
    }

    private func call(_ name: String, _ json: String = "{}", id: String = "call-1") -> AgentToolCall {
        AgentToolCall(id: id, name: name, arguments: Data(json.utf8), expectsResponse: true)
    }

    private func failure(_ message: String) -> AgentToolReply { .failure(message: message, userRejected: false) }

    // MARK: Tiers

    func testReadToolRunsWithoutApproval() async {
        let (router, control, approvals) = makeRouter()
        control.paneText = AgentPaneText(pane: "%3", text: "ok", truncated: false)
        let reply = await router.handle(call("read_pane", #"{"lines":40}"#))
        XCTAssertEqual(reply, .result(#"{"pane":"%3","text":"ok","truncated":false}"#))
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertEqual(control.calls, ["readPane(nil, lines: 40)"])
    }

    func testNavigateToolRunsWithoutApprovalAndReturnsScreen() async {
        let (router, control, approvals) = makeRouter()
        let reply = await router.handle(call("focus_pane", #"{"pane":"%3"}"#))
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertEqual(control.calls, ["focusPane(%3)"])
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(json.hasPrefix(#"{"backend":"tmux","focusedPane":"%3""#), json)
        XCTAssertTrue(json.contains(#""ok":true"#), json)
        XCTAssertTrue(json.contains(#""screen":"terminal""#), json)
    }

    func testActToolWaitsForApprovalByDefault() async {
        let (router, control, approvals) = makeRouter()
        let typed = call("type_text", #"{"text":"rm -rf build","submit":true}"#, id: "c7")
        let reply = await router.handle(typed)
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(approvals.pending.first?.detail, "rm -rf build")
        XCTAssertEqual(approvals.pending.first?.id, "c7")
        XCTAssertEqual(approvals.pending.first?.toolName, "type_text")
        XCTAssertEqual(approvals.pending.first?.title, "Type text and press Enter")
        XCTAssertEqual(approvals.pending.first?.call, typed)
        XCTAssertEqual(approvals.pending.first?.isMCP, false)
        XCTAssertNil(approvals.pending.first?.target)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testTypeFreelySkipsApprovalForActButNotDestructive() async {
        let (router, control, approvals) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let typed = await router.handle(call("type_text", #"{"text":"hi"}"#))
        XCTAssertEqual(typed, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["typeText(hi, submit: false)"])

        let closed = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "c2"))
        XCTAssertEqual(closed, .pending)
        XCTAssertEqual(approvals.pending.map(\.id), ["c2"])
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"))
        XCTAssertEqual(control.calls, ["typeText(hi, submit: false)"])
    }

    func testAllowlistedCommandRunsWithoutApproval() async {
        let (router, control, approvals) = makeRouter()
        control.commandResult = AgentPaneText(pane: "%3", text: "clean", truncated: false)
        for command in ["git status", "  git status --short", "ls", "ls -la", "pwd", "cat README.md", "xcodebuild test -scheme Remux"] {
            let reply = await router.handle(call("run_command", #"{"command":"\#(command)"}"#))
            XCTAssertEqual(reply, .result(#"{"ok":true,"pane":"%3","text":"clean","truncated":false}"#), command)
        }
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertEqual(control.calls.first, "runCommand(git status, pane: nil)")
    }

    func testAllowlistPrefixDoesNotMatchChainedCommands() async {
        let (router, control, approvals) = makeRouter()
        let commands = [
            "git status; rm -rf ~", "git status && rm -rf ~", "git status || rm -rf ~",
            "git status | sh", "ls `rm -rf ~`", "ls $(rm -rf ~)", "cat x > ~/.zshrc", "cat < /etc/passwd",
            "ls & rm -rf ~", "ls\nrm -rf ~", "lsof", "git statusx", "catalog", "rm -rf ~",
        ]
        for (index, command) in commands.enumerated() {
            let json = String(data: try! JSONSerialization.data(withJSONObject: ["command": command]), encoding: .utf8)!
            let reply = await router.handle(call("run_command", json, id: "c\(index)"))
            XCTAssertEqual(reply, .pending, command)
        }
        XCTAssertEqual(approvals.pending.count, commands.count)
        XCTAssertEqual(approvals.pending.first?.detail, "git status; rm -rf ~")
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testApprovalTargetComesFromArguments() async {
        let (router, _, approvals) = makeRouter()
        _ = await router.handle(call("run_command", #"{"command":"make","pane":"%9"}"#, id: "a"))
        _ = await router.handle(call("close_window", #"{"window":"logs"}"#, id: "b"))
        _ = await router.handle(call("rename_window", #"{"window":"2","name":"api"}"#, id: "c"))
        _ = await router.handle(call("send_keys", #"{"keys":["C-c","Enter"]}"#, id: "d"))
        XCTAssertEqual(approvals.pending.map(\.target), [.pane("%9"), .window("logs"), .window("2"), nil])
        XCTAssertEqual(approvals.pending.map(\.detail), ["make", "logs", "api", "C-c Enter"])
    }

    func testApprovalRequestValidatesArgumentsFirst() async {
        let (router, _, approvals) = makeRouter()
        let reply = await router.handle(call("send_keys", #"{"keys":["Bogus"]}"#))
        guard case .failure(let message, false) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(message.contains("Bogus"), message)
        XCTAssertTrue(approvals.pending.isEmpty)
    }

    func testExecuteSkipsPolicyAndRunsStoredCall() async {
        let (router, control, approvals) = makeRouter()
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "x"))
        let request = try! XCTUnwrap(approvals.resolve(id: "x", approved: true))
        XCTAssertTrue(approvals.pending.isEmpty)
        let reply = await router.execute(request.call)
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["closePane(%3)"])
    }

    func testResolveApprovalRunsOrDeclines() async {
        let (router, control, _) = makeRouter()
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "x"))
        _ = await router.handle(call("close_window", #"{"window":"1"}"#, id: "y"))
        let declined = await router.resolveApproval(id: "y", approved: false)
        XCTAssertEqual(declined, .failure(message: "The user declined close_window.", userRejected: true))
        let approved = await router.resolveApproval(id: "x", approved: true)
        XCTAssertEqual(approved, .result(#"{"ok":true}"#))
        let missing = await router.resolveApproval(id: "nope", approved: true)
        XCTAssertNil(missing)
        XCTAssertEqual(control.calls, ["closePane(%3)"])
    }

    // MARK: Failures

    func testInvalidArgumentsNameTheField() async {
        let (router, _, _) = makeRouter()
        let reply = await router.handle(call("read_pane", #"{"lines":"x"}"#))
        XCTAssertEqual(reply, failure("lines must be an integer."))
        let range = await router.handle(call("read_pane", #"{"lines":900}"#))
        XCTAssertEqual(range, failure("lines must be between 1 and 500."))
        let missing = await router.handle(call("focus_pane", "{}"))
        XCTAssertEqual(missing, failure("pane is required."))
        let pane = await router.handle(call("read_pane", #"{"pane":3}"#))
        XCTAssertEqual(pane, failure("pane must be a string."))
        let notObject = await router.handle(call("read_pane", "[1]"))
        XCTAssertEqual(notObject, failure("arguments must be a JSON object."))
        let direction = await router.handle(call("split_pane", #"{"direction":"left"}"#))
        XCTAssertEqual(direction, .pending, "act tools ask first; the handler validates on execute")
        let executed = await router.execute(call("split_pane", #"{"direction":"left"}"#))
        XCTAssertEqual(executed, failure("direction must be right or down."))
    }

    func testTerminalToolOnHomeFails() async {
        let (router, control, approvals) = makeRouter()
        control.screenValue = .home
        let reply = await router.handle(call("focus_pane", #"{"pane":"%3"}"#))
        XCTAssertEqual(reply, failure("No terminal is open. Call open_session first."))
        let typed = await router.handle(call("type_text", #"{"text":"x"}"#))
        XCTAssertEqual(typed, failure("No terminal is open. Call open_session first."))
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testSwitchSessionToClosedSessionSuggestsListSessions() async {
        let (router, control, _) = makeRouter()
        control.errors["switchSession"] = AgentControlError.notFound(
            kind: "session", name: "logs", hint: "Call list_sessions to see what exists."
        )
        let reply = await router.handle(call("switch_session", #"{"session":"logs"}"#))
        XCTAssertEqual(reply, failure("No session named logs. Call list_sessions to see what exists."))
    }

    func testTmuxOnlyToolInHerdrSessionFails() async {
        let (router, control, approvals) = makeRouter(policy: AgentApprovalPolicy(fullControlEnabled: true))
        guard case .terminal(var state) = control.screenValue else { return XCTFail() }
        state.backend = .herdr
        control.screenValue = .terminal(state)
        for (name, json) in [("kill_session", #"{"session":"work"}"#), ("tmux", #"{"args":["ls"]}"#)] {
            let reply = await router.handle(call(name, json))
            XCTAssertEqual(reply, failure("This works only in tmux sessions."), name)
        }
        let shared = await router.handle(call("focus_pane", #"{"pane":"%3"}"#))
        guard case .result = shared else { return XCTFail("\(shared)") }
        XCTAssertTrue(approvals.pending.isEmpty)
    }

    func testUnknownToolReturnsFailureListingNearestName() async {
        let (router, _, _) = makeRouter()
        let reply = await router.handle(call("read_panes"))
        XCTAssertEqual(reply, failure("Unknown tool read_panes. Did you mean read_pane?"))
        let far = await router.handle(call("zzzzzzzzzzzzzzzz"))
        guard case .failure(let message, false) = far else { return XCTFail("\(far)") }
        XCTAssertTrue(message.hasPrefix("Unknown tool zzzzzzzzzzzzzzzz. Available tools: "), message)
    }

    func testControlErrorsMapToMessages() async {
        let (router, control, _) = makeRouter()
        control.errors["readPane"] = SomeError()
        let other = await router.handle(call("read_pane"))
        XCTAssertEqual(other, failure("The pipe broke."))
        control.errors["sessions"] = AgentControlError.failed("Can't reach mac-mini.")
        let controlError = await router.handle(call("list_sessions", #"{"server":"mac-mini"}"#))
        XCTAssertEqual(controlError, failure("Can't reach mac-mini."))
    }

    func testSlowToolTimesOut() async {
        let (router, control, _) = makeRouter(timeouts: AgentToolTimeouts(standard: .milliseconds(50), long: .seconds(60)))
        control.hangingMethods = ["readPane"]
        let reply = await router.handle(call("read_pane"))
        XCTAssertEqual(reply, failure("read_pane took too long and was stopped."))
    }

    func testRunCommandAndOpenSessionGetTheLongTimeout() {
        let timeouts = AgentToolTimeouts()
        XCTAssertEqual(timeouts.limit(for: "run_command"), .seconds(120))
        XCTAssertEqual(timeouts.limit(for: "open_session"), .seconds(120))
        XCTAssertEqual(timeouts.limit(for: "read_pane"), .seconds(20))
    }

    // MARK: Redaction

    func testRunCommandOutputIsRedacted() async {
        let (router, control, _) = makeRouter(
            policy: AgentApprovalPolicy(fullControlEnabled: true),
            redactor: MarkingRedactor()
        )
        control.commandResult = AgentPaneText(pane: "%3", text: "token SECRET", truncated: false)
        let run = await router.handle(call("run_command", #"{"command":"git log"}"#))
        XCTAssertEqual(run, .result(#"{"ok":true,"pane":"%3","text":"token [redacted]","truncated":false}"#))

        control.paneText = AgentPaneText(pane: "%3", text: "SECRET", truncated: true)
        let read = await router.handle(call("read_pane"))
        XCTAssertEqual(read, .result(#"{"pane":"%3","text":"[redacted]","truncated":true}"#))

        control.tmuxOutput = "SECRET=1"
        let tmux = await router.execute(call("tmux", #"{"args":["show-environment"]}"#))
        XCTAssertEqual(tmux, .result(#"{"output":"[redacted]=1"}"#))

        control.errors["tmux"] = AgentControlError.failed("bad SECRET")
        let tmuxError = await router.execute(call("tmux", #"{"args":["show-environment"]}"#))
        XCTAssertEqual(tmuxError, failure("bad [redacted]"))
    }

    // MARK: Tool specifics

    func testTmuxToolNeedsFullControl() async {
        let (router, control, _) = makeRouter()
        let reply = await router.handle(call("tmux", #"{"args":["ls"]}"#))
        XCTAssertEqual(reply, failure("The tmux tool is off. The user can turn on full control in Remux settings."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testTmuxToolIsAlwaysApproved() async {
        let (router, _, approvals) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true, fullControlEnabled: true))
        let reply = await router.handle(call("tmux", ##"{"args":["display-message","-p","#{pane_id}"]}"##))
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(approvals.pending.first?.detail, "display-message -p '#{pane_id}'")
    }

    func testTmuxToolChecksEscapeHatchPolicyFirst() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(fullControlEnabled: true))
        let reply = await router.execute(call("tmux", #"{"args":["kill-server"]}"#))
        guard case .failure(let message, false) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(message.contains("kill-server"), message)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testTmuxToolQuotesArgumentsSoTheyCannotChain() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(fullControlEnabled: true))
        _ = await router.execute(call("tmux", #"{"args":["list-sessions",";","kill-server"]}"#))
        _ = await router.execute(call("tmux", #"{"args":["display-message","it's $HOME ~"]}"#))
        XCTAssertEqual(control.calls, [
            "tmux(list-sessions ';' kill-server)",
            #"tmux(display-message 'it'\''s $HOME ~')"#,
        ])
        XCTAssertEqual(TmuxEscapeHatchPolicy.words(#"display-message 'it'\''s $HOME ~'"#), ["display-message", "it's $HOME ~"])

        let newline = await router.execute(call("tmux", #"{"args":["display-message","x\nkill-server"]}"#))
        XCTAssertEqual(newline, failure("args can't contain line breaks or control characters."))
        let empty = await router.execute(call("tmux", #"{"args":[]}"#))
        XCTAssertEqual(empty, failure("args must not be empty."))
        XCTAssertEqual(control.calls.count, 2)
    }

    func testUpdateSettingsNeedsThemeOrFontSize() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let empty = await router.handle(call("update_settings"))
        XCTAssertEqual(empty, failure("Provide theme, font_size, or both."))
        let badTheme = await router.handle(call("update_settings", #"{"theme":"neon"}"#))
        guard case .failure(let message, false) = badTheme else { return XCTFail("\(badTheme)") }
        XCTAssertTrue(message.hasPrefix("theme must be one of: "), message)
        let badSize = await router.handle(call("update_settings", #"{"font_size":40}"#))
        XCTAssertEqual(badSize, failure("font_size must be between 5 and 24."))
        let reply = await router.handle(call("update_settings", #"{"theme":"dracula","font_size":12}"#))
        XCTAssertEqual(control.calls, ["updateSettings(theme: dracula, fontSize: 12.0)", "settings()"])
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(json.contains(#""ok":true"#), json)
    }

    func testGetSettingsListsThemes() async {
        let (router, control, _) = makeRouter()
        control.settingsValue = TerminalSettings(fontSize: 12, theme: .dracula)
        let reply = await router.handle(call("get_settings"))
        let themes = TerminalTheme.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        XCTAssertEqual(reply, .result(#"{"font_size":12,"theme":"dracula","themes":[\#(themes)]}"#))
    }

    func testSendKeysParsesNames() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let reply = await router.handle(call("send_keys", #"{"keys":["C-c","Up","Enter"]}"#))
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["sendKeys(C-c Up Enter)"])
    }

    func testReadToolsReturnLists() async {
        let (router, control, _) = makeRouter()
        control.serversValue = [AgentServerSummary(name: "mac-mini", host: "10.0.0.2", sessionCount: nil)]
        control.sessionsValue = [AgentSessionSummary(name: "work", backend: "tmux", attached: true)]
        let servers = await router.handle(call("list_servers"))
        XCTAssertEqual(servers, .result(#"{"servers":[{"host":"10.0.0.2","name":"mac-mini"}]}"#))
        let sessions = await router.handle(call("list_sessions", #"{"server":"mac-mini"}"#))
        XCTAssertEqual(sessions, .result(#"{"server":"mac-mini","sessions":[{"attached":true,"backend":"tmux","name":"work"}]}"#))
        control.screenValue = .home
        let screen = await router.handle(call("get_screen_state"))
        XCTAssertEqual(screen, .result(#"{"screen":"home"}"#))
    }

    func testDisconnectDefaultsToCurrentSession() async {
        let (router, control, approvals) = makeRouter()
        _ = await router.handle(call("disconnect", "{}", id: "d"))
        XCTAssertEqual(approvals.pending.first?.detail, "The session on screen")
        let reply = await router.execute(call("disconnect"))
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["disconnect(nil)"])
    }
}
