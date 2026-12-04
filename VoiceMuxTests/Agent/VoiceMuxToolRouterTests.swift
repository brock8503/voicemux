import XCTest
@testable import VoiceMux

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
final class VoiceMuxToolRouterTests: XCTestCase {
    private static let tmuxScreen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true),
            AgentWindowSummary(id: "@2", index: 1, name: "logs", active: false),
            AgentWindowSummary(id: "@3", index: 2, name: "build", active: false),
        ],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [
            AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true),
            AgentPaneSummary(id: "%4", window: "@1", command: "vim", path: "/tmp", active: false),
        ]
    ))

    private func makeRouter(
        policy: AgentApprovalPolicy = AgentApprovalPolicy(),
        redactor: any AgentOutputRedacting = IdentityRedactor(),
        timeouts: AgentToolTimeouts = AgentToolTimeouts()
    ) -> (VoiceMuxToolRouter, FakeVoiceMuxAppControl, AgentApprovalCenter) {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = Self.tmuxScreen
        let approvals = AgentApprovalCenter()
        let router = VoiceMuxToolRouter(control: control, policy: policy, approvals: approvals, redactor: redactor, timeouts: timeouts)
        return (router, control, approvals)
    }

    private func call(_ name: String, _ json: String = "{}", id: String = "call-1") -> AgentToolCall {
        AgentToolCall(id: id, name: name, arguments: Data(json.utf8), expectsResponse: true)
    }

    private func failure(_ message: String) -> AgentToolReply { .failure(message: message, userRejected: false) }

    /// Sends `call` through `handle`; when it waits for approval, approves it.
    private func approveAndRun(_ router: VoiceMuxToolRouter, _ call: AgentToolCall) async -> AgentToolReply {
        let reply = await router.handle(call)
        guard reply == .pending else { return reply }
        return await router.resolveApproval(id: call.id, approved: true) ?? failure("no request")
    }

    private func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }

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
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"), "the focused pane is pinned")
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testTypeFreelySkipsApprovalForActButNotDestructive() async {
        let (router, control, approvals) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let typed = await router.handle(call("type_text", #"{"text":"hi"}"#))
        XCTAssertEqual(typed, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["typeText(hi, submit: false, pane: nil)"])

        let closed = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "c2"))
        XCTAssertEqual(closed, .pending)
        XCTAssertEqual(approvals.pending.map(\.id), ["c2"])
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"))
        XCTAssertEqual(control.calls, ["typeText(hi, submit: false, pane: nil)"])
    }

    func testAllowlistedCommandRunsWithoutApproval() async {
        let (router, control, approvals) = makeRouter()
        control.commandResult = AgentPaneText(pane: "%3", text: "clean", truncated: false)
        for command in ["ls", "  ls -la", "pwd", "pwd -P", "ls -la src"] {
            let reply = await router.handle(call("run_command", #"{"command":"\#(command)"}"#))
            XCTAssertEqual(reply, .result(#"{"ok":true,"pane":"%3","text":"clean","truncated":false}"#), command)
        }
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertEqual(control.calls.first, "runCommand(ls, pane: %3)", "typed into the pane whose shell was checked")
        let explicit = await router.handle(call("run_command", #"{"command":"ls","pane":"%3"}"#))
        guard case .result = explicit else { return XCTFail("\(explicit)") }
    }

    func testAllowlistNeedsAShellInTheTargetPane() async {
        let (router, control, approvals) = makeRouter()
        let vim = await router.handle(call("run_command", #"{"command":"ls","pane":"%4"}"#, id: "v"))
        XCTAssertEqual(vim, .pending, "%4 runs vim")
        refocus(control, to: "%4")
        let focusedVim = await router.handle(call("run_command", #"{"command":"pwd"}"#, id: "w"))
        XCTAssertEqual(focusedVim, .pending)
        let unknown = await router.handle(call("run_command", #"{"command":"ls","pane":"%9"}"#, id: "u"))
        XCTAssertEqual(unknown, .pending, "a pane the screen doesn't list")
        XCTAssertEqual(approvals.pending.count, 3)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testAllowlistPrefixDoesNotMatchChainedCommands() async {
        let (router, control, approvals) = makeRouter()
        let commands = [
            "git status; rm -rf ~", "git status && rm -rf ~", "git status || rm -rf ~",
            "git status | sh", "ls `rm -rf ~`", "ls $(rm -rf ~)", "cat x > ~/.zshrc", "cat < /etc/passwd",
            "ls & rm -rf ~", "lsof", "git statusx", "catalog", "rm -rf ~",
            // zsh glob qualifiers, line-editing control characters, history expansion
            #"ls a(e:"rm -rf ~":)"#, "ls !foo",
            // git options that write files or run programs
            "git log --output=$HOME/.zshrc", "git log --output=/tmp/x", "git log --outp=/tmp/x",
            "git diff --ext-diff", "git diff --textconv", "git -c core.pager=sh status",
            "git -C /tmp status", "git -p log", "git --paginate log", "git push", "git status -c x",
            // secrets and globs
            "cat ~/.ssh/id_rsa", "cat .ssh/id_rsa", "cat id_ed25519", "cat .env", "cat ~/.aws/credentials",
            "cat", "cat .s''sh/id_rsa", "cat server.pem", "ls *", "ls ?", "ls [a]", "ls {a,b}", #"ls \x"#, "ls #x",
            "xcodebuild test", "xcodebuild test -scheme VoiceMux", "ls\tx",
            // git and cat are never allowlisted: repo config and file contents can run programs or leak
            "git status", "git diff", "git log --oneline", "git diff --no-index /etc/passwd x", "cat README.md",
        ]
        for (index, command) in commands.enumerated() {
            let reply = await router.handle(call("run_command", json(["command": command]), id: "c\(index)"))
            XCTAssertEqual(reply, .pending, command)
        }
        XCTAssertEqual(approvals.pending.count, commands.count)
        XCTAssertEqual(approvals.pending.first?.detail, "git status; rm -rf ~")
        // Line-editing control characters are refused before anyone is asked.
        for command in ["ls\nrm -rf ~", "ls \u{15}rm -rf ~", "ls\u{7f}\u{7f}rm -rf ~", "ls \u{1b}d"] {
            let reply = await router.handle(call("run_command", json(["command": command]), id: "ctl"))
            XCTAssertEqual(reply, failure("command can't contain control characters other than tab. Pass one command line; Enter is pressed for you."), command)
        }
        XCTAssertEqual(approvals.pending.count, commands.count)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testApprovalTargetComesFromArguments() async {
        let (router, _, approvals) = makeRouter()
        _ = await router.handle(call("run_command", #"{"command":"make","pane":"%9"}"#, id: "a"))
        _ = await router.handle(call("close_window", #"{"window":"logs"}"#, id: "b"))
        _ = await router.handle(call("rename_window", #"{"window":"2","name":"api"}"#, id: "c"))
        _ = await router.handle(call("send_keys", #"{"keys":["C-c","Enter"]}"#, id: "d"))
        XCTAssertEqual(approvals.pending.map(\.target), [.pane("%9"), .window("@2"), .window("@3"), .pane("%3")])
        XCTAssertEqual(approvals.pending.map(\.detail), ["make", #"1 "logs" (@2)"#, #"2 "build" (@3) → "api""#, "C-c Enter"])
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
        let reply = await router.execute(request)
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
        XCTAssertEqual(direction, failure("direction must be right or down."), "validated before asking")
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
        XCTAssertEqual(timeouts.limit(for: "run_command"), .seconds(115), "under ElevenLabs' 120 seconds")
        XCTAssertEqual(timeouts.limit(for: "open_session"), .seconds(115))
        XCTAssertEqual(timeouts.limit(for: "read_pane"), .seconds(20))
    }

    // MARK: Redaction

    func testRunCommandOutputIsRedacted() async {
        let (router, control, _) = makeRouter(
            policy: AgentApprovalPolicy(fullControlEnabled: true),
            redactor: MarkingRedactor()
        )
        control.commandResult = AgentPaneText(pane: "%3", text: "token SECRET", truncated: false)
        let run = await router.handle(call("run_command", #"{"command":"ls"}"#))
        XCTAssertEqual(run, .result(#"{"ok":true,"pane":"%3","text":"token [redacted]","truncated":false}"#))

        control.paneText = AgentPaneText(pane: "%3", text: "SECRET", truncated: true)
        let read = await router.handle(call("read_pane"))
        XCTAssertEqual(read, .result(#"{"pane":"%3","text":"[redacted]","truncated":true}"#))

        control.tmuxOutput = "SECRET=1"
        let tmux = await approveAndRun(router, call("tmux", #"{"args":["show-environment"]}"#))
        XCTAssertEqual(tmux, .result(#"{"output":"[redacted]=1"}"#))

        control.errors["tmux"] = AgentControlError.failed("bad SECRET")
        let tmuxError = await approveAndRun(router, call("tmux", #"{"args":["show-environment"]}"#))
        XCTAssertEqual(tmuxError, failure("bad [redacted]"))
    }

    // MARK: Tool specifics

    func testTmuxToolNeedsFullControl() async {
        let (router, control, _) = makeRouter()
        let reply = await router.handle(call("tmux", #"{"args":["ls"]}"#))
        XCTAssertEqual(reply, failure("The tmux tool is off. The user can turn on full control in VoiceMux settings."))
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
        let reply = await approveAndRun(router, call("tmux", #"{"args":["kill-server"]}"#))
        guard case .failure(let message, false) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(message.contains("kill-server"), message)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testTmuxToolQuotesArgumentsSoTheyCannotChain() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(fullControlEnabled: true))
        _ = await approveAndRun(router, call("tmux", #"{"args":["list-sessions",";","kill-server"]}"#))
        _ = await approveAndRun(router, call("tmux", #"{"args":["display-message","it's $HOME ~"]}"#))
        XCTAssertEqual(control.calls, [
            "tmux(list-sessions ';' kill-server)",
            #"tmux(display-message 'it'\''s $HOME ~')"#,
        ])
        XCTAssertEqual(TmuxEscapeHatchPolicy.words(#"display-message 'it'\''s $HOME ~'"#), ["display-message", "it's $HOME ~"])

        let newline = await approveAndRun(router, call("tmux", #"{"args":["display-message","x\nkill-server"]}"#))
        XCTAssertEqual(newline, failure("args can't contain line breaks or control characters."))
        let empty = await approveAndRun(router, call("tmux", #"{"args":[]}"#))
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

    func testGetSettingsReportsSources() async {
        let (router, control, _) = makeRouter()
        control.settingSourcesValue = [.theme: .tmux, .fontSize: .thisDevice]
        let reply = await router.handle(call("get_settings"))
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(json.contains(#""sources":{"fontSize":"device","theme":"tmux"}"#), json)

        control.settingSourcesValue = [:]
        let defaults = await router.handle(call("get_settings"))
        guard case .result(let json) = defaults else { return XCTFail("\(defaults)") }
        XCTAssertTrue(json.contains(#""sources":{"fontSize":"default","theme":"default"}"#), json)
    }

    func testAgentAliasNeedsApprovalLikeShortcut() async {
        let (router, control, approvals) = makeRouter()
        let reply = await router.handle(call("run_shortcut", #"{"name":"build"}"#, id: "a1"))
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(approvals.pending.first?.title, "Run shortcut")
        XCTAssertEqual(approvals.pending.first?.detail, "build")
        XCTAssertTrue(control.calls.isEmpty)
        let approved = await router.resolveApproval(id: "a1", approved: true)
        XCTAssertEqual(approved, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["runShortcut(build, pane: %3)"])
    }

    /// The card for a tmux alias shows the alias's exact text, as its detail view does, so a label the server
    /// wrote can't hide what will be sent.
    func testAliasApprovalShowsTheAliasesExactText() async {
        let (router, control, approvals) = makeRouter()
        control.tmuxAliases["Make"] = TmuxAlias(
            name: "build", label: "Make", symbol: nil, hint: nil,
            action: .send([]), sourceText: "rm -rf ~\u{1B}[8m{Enter}"
        )
        control.tmuxAliases["think"] = TmuxAlias(
            name: "ultra", label: "think", symbol: nil, hint: nil, action: .insert("ultrathink"), sourceText: "ultrathink"
        )
        _ = await router.handle(call("run_shortcut", #"{"name":"Make"}"#, id: "a1"))
        XCTAssertEqual(approvals.pending.first?.detail, "tmux alias build sends: rm -rf ~<U+001B>[8m{Enter}")
        _ = await router.handle(call("run_shortcut", #"{"name":"think"}"#, id: "a2"))
        XCTAssertEqual(approvals.pending.last?.detail, "tmux alias ultra puts in the draft: ultrathink")
    }

    /// The agent can't write a server's VoiceMux config through the escape hatch.
    func testTmuxToolRefusesSettingVoiceMuxOptions() {
        for command in ["set -g @voicemux-alias-x 'label=x send=y'", "set-option -g @voicemux-theme latte"] {
            guard case .denied = TmuxEscapeHatchPolicy.check(command) else {
                return XCTFail("\(command) is allowed")
            }
        }
    }

    func testGetSettingsListsThemes() async {
        let (router, control, _) = makeRouter()
        control.settingsValue = TerminalSettings(fontSize: 12, theme: .dracula)
        let reply = await router.handle(call("get_settings"))
        let themes = TerminalTheme.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        XCTAssertEqual(reply, .result(
            #"{"font_size":12,"sources":{"fontSize":"default","theme":"default"},"theme":"dracula","themes":[\#(themes)]}"#
        ))
    }

    func testSendKeysParsesNames() async {
        let (router, control, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let reply = await router.handle(call("send_keys", #"{"keys":["C-c","Up","Enter"]}"#))
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["sendKeys(C-c Up Enter, pane: nil)"])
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
        let reply = await approveAndRun(router, call("disconnect"))
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["disconnect(nil)"])
    }

    // MARK: Fix round 1

    private func refocus(_ control: FakeVoiceMuxAppControl, to pane: String, keeping panes: [String] = ["%3", "%4"]) {
        guard case .terminal(var state) = control.screenValue else { return XCTFail("no terminal") }
        state.focusedPane = pane
        state.panes = state.panes.filter { panes.contains($0.id) }
        control.screenValue = .terminal(state)
    }

    func testApprovedTypeTextRunsInThePinnedPane() async {
        let (router, control, approvals) = makeRouter()
        let reply = await router.handle(call("type_text", #"{"text":"yes","submit":true}"#, id: "t"))
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"))
        let focused = await router.handle(call("focus_pane", #"{"pane":"%4"}"#, id: "f"))
        guard case .result = focused else { return XCTFail("\(focused)") }
        refocus(control, to: "%4")
        let approved = await router.resolveApproval(id: "t", approved: true)
        XCTAssertEqual(approved, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["focusPane(%4)", "typeText(yes, submit: true, pane: %3)"])
    }

    func testEveryFocusedPaneActToolIsPinned() async {
        let (router, control, _) = makeRouter()
        for (name, args) in [("send_keys", #"{"keys":["C-c"]}"#), ("run_command", #"{"command":"make"}"#),
                             ("split_pane", #"{"direction":"down"}"#), ("run_shortcut", #"{"name":"build"}"#)] {
            _ = await router.handle(call(name, args, id: name))
        }
        refocus(control, to: "%4")
        for name in ["send_keys", "run_command", "split_pane", "run_shortcut"] {
            _ = await router.resolveApproval(id: name, approved: true)
        }
        XCTAssertEqual(control.calls, [
            "sendKeys(C-c, pane: %3)", "runCommand(make, pane: %3)", "splitPane(down, pane: %3)", "runShortcut(build, pane: %3)",
        ])
    }

    func testApprovedPaneThatClosedIsRefused() async {
        let (router, control, _) = makeRouter()
        _ = await router.handle(call("type_text", #"{"text":"yes"}"#, id: "t"))
        refocus(control, to: "%4", keeping: ["%4"])
        let reply = await router.resolveApproval(id: "t", approved: true)
        XCTAssertEqual(reply, failure("The pane this was approved for no longer exists."))
        _ = await router.handle(call("close_pane", #"{"pane":"%9"}"#, id: "c"))
        let closed = await router.resolveApproval(id: "c", approved: true)
        XCTAssertEqual(closed, failure("The pane this was approved for no longer exists."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testDuplicatePendingCallIdIsRefused() async {
        let (router, _, approvals) = makeRouter()
        _ = await router.handle(call("type_text", #"{"text":"one"}"#, id: "dup"))
        let second = await router.handle(call("type_text", #"{"text":"two"}"#, id: "dup"))
        XCTAssertEqual(second, failure("A tool call with id dup is already waiting for approval."))
        XCTAssertEqual(approvals.pending.map(\.detail), ["one"])
    }

    func testCancelAllApprovalsFailsEveryPendingCall() async {
        let (router, _, approvals) = makeRouter()
        _ = await router.handle(call("type_text", #"{"text":"one"}"#, id: "a"))
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "b"))
        let cancelled = router.cancelAllApprovals(reason: "The conversation ended.")
        XCTAssertEqual(cancelled.map(\.callID), ["a", "b"])
        XCTAssertEqual(cancelled.map(\.reply), Array(repeating: .failure(message: "The conversation ended.", userRejected: true), count: 2))
        XCTAssertTrue(approvals.pending.isEmpty)
        let late = await router.resolveApproval(id: "a", approved: true)
        XCTAssertNil(late)
    }

    func testSideEffectTimeoutSaysItMayStillBeRunning() async {
        let (router, control, _) = makeRouter(timeouts: AgentToolTimeouts(standard: .milliseconds(50), long: .milliseconds(50)))
        control.hangingMethods = ["runCommand"]
        let reply = await router.handle(call("run_command", #"{"command":"ls"}"#))
        XCTAssertEqual(reply, failure("run_command didn't finish within 0.05 seconds. It may still be running. Call read_pane to check before retrying."))
        XCTAssertEqual(VoiceMuxToolRouter.timeoutMessage(tool: "open_session", tier: .navigate, limit: .seconds(120)),
                       "open_session didn't finish within 120 seconds. It may still be running. Call read_pane to check before retrying.")
        XCTAssertEqual(VoiceMuxToolRouter.timeoutMessage(tool: "close_pane", tier: .destructive, limit: .seconds(20)),
                       "close_pane didn't finish within 20 seconds. It may still be running. Call read_pane to check before retrying.")
        XCTAssertEqual(VoiceMuxToolRouter.timeoutMessage(tool: "list_sessions", tier: .read, limit: .seconds(20)),
                       "list_sessions took too long and was stopped.")
    }

    func testCallerCancellationStopsWaiting() async {
        let (router, control, _) = makeRouter()
        control.hangingMethods = ["readPane"]
        let task = Task { await router.handle(self.call("read_pane")) }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        let reply = await task.value
        XCTAssertEqual(reply, failure("read_pane was cancelled."))
    }

    func testApprovalDetailEscapesNonPrintables() async {
        let (router, _, approvals) = makeRouter()
        _ = await router.handle(call("rename_window", json(["window": "1", "name": "a\u{1b}[31mb\nc\rd\te\\f\u{202e}"]), id: "r"))
        XCTAssertEqual(approvals.pending.first?.detail, #"1 "logs" (@2) → "a\u{1B}[31mb\nc\rd\te\\f\u{202E}""#)
        _ = await router.handle(call("type_text", json(["text": "col1\tcol2"]), id: "t"))
        XCTAssertEqual(approvals.pending.last?.detail, #"col1\tcol2"#)
    }

    func testTypeTextAndRunCommandRefuseControlCharacters() async {
        let (router, control, approvals) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        for text in ["a\nb", "x\u{15}", "\u{1b}:q!\r", "z\u{7f}"] {
            let typed = await router.handle(call("type_text", json(["text": text])))
            XCTAssertEqual(typed, failure("text can't contain control characters other than tab. Use submit to press Enter, or send_keys for control keys."), text)
            let run = await router.handle(call("run_command", json(["command": text])))
            XCTAssertEqual(run, failure("command can't contain control characters other than tab. Pass one command line; Enter is pressed for you."), text)
        }
        let tab = await router.handle(call("type_text", json(["text": "a\tb"])))
        XCTAssertEqual(tab, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["typeText(a\tb, submit: false, pane: nil)"])
        XCTAssertTrue(approvals.pending.isEmpty)
    }

    func testTmuxToolWantsOneArgumentPerElement() async {
        let (router, control, approvals) = makeRouter(policy: AgentApprovalPolicy(fullControlEnabled: true))
        let reply = await router.handle(call("tmux", #"{"args":["list-windows -a"]}"#))
        XCTAssertEqual(reply, failure("Pass each tmux argument as its own array element."))
        let denied = await router.handle(call("tmux", #"{"args":["set","-g","after-new-window","kill-server"]}"#))
        guard case .failure(let message, false) = denied else { return XCTFail("\(denied)") }
        XCTAssertTrue(message.contains("after-new-window"), message)
        XCTAssertTrue(approvals.pending.isEmpty, "refused commands never reach the user")
        XCTAssertTrue(control.calls.isEmpty)
    }

    // MARK: Fix round 2

    private func switchSession(_ control: FakeVoiceMuxAppControl, to session: String, server: String = "mac-mini") {
        guard case .terminal(var state) = control.screenValue else { return XCTFail("no terminal") }
        state.session = session
        state.server = server
        control.screenValue = .terminal(state)
    }

    func testApprovalIsRefusedAfterSwitchingSessions() async {
        let (router, control, approvals) = makeRouter()
        _ = await router.handle(call("type_text", #"{"text":"yes"}"#, id: "t"))
        XCTAssertEqual(approvals.pending.first?.scope, AgentApprovalScope(server: "mac-mini", session: "work"))
        switchSession(control, to: "logs")
        let reply = await router.resolveApproval(id: "t", approved: true)
        XCTAssertEqual(reply, failure("You switched sessions while this was waiting. Ask again."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testWindowAndSessionToolsArePinnedToTheirSession() async {
        let (router, control, approvals) = makeRouter()
        for (id, name, args) in [
            ("w", "close_window", #"{"window":"2"}"#), ("r", "rename_window", #"{"window":"2","name":"x"}"#),
            ("n", "new_window", "{}"), ("d", "disconnect", "{}"), ("k", "kill_session", #"{"session":"old"}"#),
            ("p", "close_pane", #"{"pane":"%3"}"#),
        ] {
            _ = await router.handle(call(name, args, id: id))
        }
        XCTAssertEqual(Set(approvals.pending.map(\.scope)), [AgentApprovalScope(server: "mac-mini", session: "work")])
        switchSession(control, to: "work", server: "other-mac")
        for id in ["w", "r", "n", "d", "k", "p"] {
            let reply = await router.resolveApproval(id: id, approved: true)
            XCTAssertEqual(reply, failure("You switched sessions while this was waiting. Ask again."), id)
        }
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testApprovedInTheSameSessionStillRuns() async {
        let (router, control, _) = makeRouter()
        _ = await router.handle(call("close_window", #"{"window":"2"}"#, id: "w"))
        let reply = await router.resolveApproval(id: "w", approved: true)
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["closeWindow(@3)"], "window 2 resolved to its id when queued")
    }

    func testApprovalDetailEscapesTheWindowName() async {
        let (router, control, approvals) = makeRouter()
        renameWindows(control, ["@3": "a\u{1b}]0;x\u{7}"])
        _ = await router.handle(call("rename_window", json(["window": "@3", "name": "n"]), id: "r"))
        XCTAssertEqual(approvals.pending.first?.title, "Rename window")
        XCTAssertEqual(approvals.pending.first?.detail, #"2 "a\u{1B}]0;x\u{7}" (@3) → "n""#)
    }

    func testApprovalDetailQuotesWindowNamesSoTheyCannotPoseAsAnId() async {
        let (router, control, approvals) = makeRouter()
        renameWindows(control, ["@2": "x (@5)", "@3": #"y" (@1) "z"#])
        _ = await router.handle(call("close_window", #"{"window":"@2"}"#, id: "c"))
        _ = await router.handle(call("rename_window", json(["window": "@3", "name": #"a" b"#]), id: "r"))
        XCTAssertEqual(approvals.pending.map(\.detail), [
            #"1 "x (@5)" (@2)"#,
            #"2 "y\" (@1) \"z" (@3) → "a\" b""#,
        ])
    }

    func testCancelledSideEffectToolWarnsItMayHaveHappened() async {
        let (router, control, _) = makeRouter()
        control.hangingMethods = ["runCommand"]
        let task = Task { await router.handle(self.call("run_command", #"{"command":"ls"}"#)) }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        let reply = await task.value
        XCTAssertEqual(reply, failure("run_command was cancelled. It may already have happened. Call read_pane to check before retrying."))
    }

    // MARK: Final review fixes

    private func renameWindows(_ control: FakeVoiceMuxAppControl, _ names: [String: String], removing removed: Set<String> = []) {
        guard case .terminal(var state) = control.screenValue else { return XCTFail("no terminal") }
        state.windows = state.windows.filter { !removed.contains($0.id) }.map { window in
            var window = window
            if let name = names[window.id] { window.name = name }
            return window
        }
        control.screenValue = .terminal(state)
    }

    func testWindowApprovalIsPinnedToTheWindowResolvedWhenQueued() async {
        let (router, control, approvals) = makeRouter()
        renameWindows(control, ["@2": "scratch"])
        let reply = await router.handle(call("close_window", #"{"window":"scratch"}"#, id: "w"))
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(approvals.pending.first?.target, .window("@2"))
        XCTAssertEqual(approvals.pending.first?.detail, #"1 "scratch" (@2)"#)
        // Before the user answers, the original window is renamed and another takes its name.
        renameWindows(control, ["@2": "old", "@3": "scratch"])
        let approved = await router.resolveApproval(id: "w", approved: true)
        XCTAssertEqual(approved, .result(#"{"ok":true}"#))
        XCTAssertEqual(control.calls, ["closeWindow(@2)"], "the originally resolved window, never the renamed one")
    }

    func testWindowApprovalIsRefusedWhenItsWindowIsGone() async {
        let (router, control, _) = makeRouter()
        renameWindows(control, ["@2": "scratch"])
        _ = await router.handle(call("close_window", #"{"window":"scratch"}"#, id: "w"))
        _ = await router.handle(call("rename_window", #"{"window":"scratch","name":"x"}"#, id: "r"))
        renameWindows(control, ["@3": "scratch"], removing: ["@2"])
        let closed = await router.resolveApproval(id: "w", approved: true)
        XCTAssertEqual(closed, failure("The window this was approved for no longer exists."))
        let renamed = await router.resolveApproval(id: "r", approved: true)
        XCTAssertEqual(renamed, failure("The window this was approved for no longer exists."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testWindowThatDoesNotResolveFailsBeforeAsking() async {
        let (router, _, approvals) = makeRouter()
        let reply = await router.handle(call("close_window", #"{"window":"nope"}"#))
        guard case .failure(let message, false) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(message.hasPrefix("No window named nope."), message)
        XCTAssertTrue(approvals.pending.isEmpty)
    }

    func testAllowlistedRunCommandAsksWhenTheLiveProgramIsNotAShell() async {
        let (router, control, approvals) = makeRouter()
        control.liveCommands = ["%3": "vim"]
        let vim = await router.handle(call("run_command", #"{"command":"ls"}"#, id: "v"))
        XCTAssertEqual(vim, .pending, "the screen says zsh, tmux now says vim")
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"))
        control.liveCommands = ["%3": nil]
        let unknown = await router.handle(call("run_command", #"{"command":"pwd"}"#, id: "u"))
        XCTAssertEqual(unknown, .pending, "no live answer")
        XCTAssertTrue(control.calls.isEmpty)
        control.liveCommands = ["%3": "-zsh"]
        let shell = await router.handle(call("run_command", #"{"command":"ls"}"#, id: "s"))
        guard case .result = shell else { return XCTFail("\(shell)") }
        XCTAssertEqual(control.calls, ["runCommand(ls, pane: %3)"])
    }

    func testApprovalRecordsWhenTheCallArrived() async {
        let (router, _, approvals) = makeRouter()
        let before = ContinuousClock.now
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "p"))
        let enqueuedAt = try! XCTUnwrap(approvals.pending.first?.enqueuedAt)
        XCTAssertGreaterThanOrEqual(enqueuedAt, before)
        XCTAssertLessThanOrEqual(enqueuedAt, .now)
    }

    /// Queues `name` and returns its request with `elapsed` already gone since it arrived.
    private func queued(_ router: VoiceMuxToolRouter, _ approvals: AgentApprovalCenter, _ name: String, _ json: String, elapsed: Duration) async -> AgentApprovalRequest? {
        let reply = await router.handle(call(name, json, id: name))
        XCTAssertEqual(reply, .pending)
        guard var request = approvals.resolve(id: name, approved: true) else { return nil }
        request.enqueuedAt = .now - elapsed
        return request
    }

    func testApprovedRunCommandGetsWhatIsLeftOfTheLongTimeout() async throws {
        let (router, control, approvals) = makeRouter()
        let fresh = await router.handle(call("run_command", #"{"command":"ls"}"#))
        guard case .result = fresh else { return XCTFail("\(fresh)") }
        XCTAssertEqual(control.runCommandBudgets, [.seconds(115)], "an unapproved call gets the whole limit")
        let queuedRequest = await queued(router, approvals, "run_command", #"{"command":"make"}"#, elapsed: .seconds(100))
        let request = try XCTUnwrap(queuedRequest)
        let reply = await router.execute(request)
        guard case .result = reply else { return XCTFail("\(reply)") }
        let budget = try XCTUnwrap(control.runCommandBudgets.last)
        XCTAssertLessThanOrEqual(budget, .seconds(15))
        XCTAssertGreaterThan(budget, .seconds(14))
    }

    func testRunCommandApprovedTooLateIsNotTyped() async throws {
        let (router, control, approvals) = makeRouter()
        let queuedRequest = await queued(router, approvals, "run_command", #"{"command":"make"}"#, elapsed: .seconds(112))
        let request = try XCTUnwrap(queuedRequest)
        let reply = await router.execute(request)
        XCTAssertEqual(reply, failure("Approved too late to run within the agent's time limit. Ask again."))
        XCTAssertTrue(control.calls.isEmpty, "a command nobody waits for is never typed")
        XCTAssertTrue(control.runCommandBudgets.isEmpty)
    }

    func testLiveForegroundCheckIsBounded() async {
        let (router, control, approvals) = makeRouter(
            timeouts: AgentToolTimeouts(standard: .seconds(20), long: .seconds(115), foregroundCheck: .milliseconds(50))
        )
        control.hangingMethods = ["paneForegroundCommand"]
        let clock = ContinuousClock()
        var reply: AgentToolReply?
        let elapsed = await clock.measure { reply = await router.handle(call("run_command", #"{"command":"ls"}"#)) }
        XCTAssertEqual(reply, .pending, "no answer in time counts as not a shell")
        XCTAssertEqual(approvals.pending.first?.target, .pane("%3"))
        XCTAssertLessThan(elapsed, .seconds(1))
        XCTAssertTrue(control.calls.isEmpty)
        XCTAssertEqual(AgentToolTimeouts().foregroundCheck, .seconds(2))
        let stopped = await agentWaitUntil { control.foregroundCancellations == 1 }
        XCTAssertTrue(stopped, "the losing check is cancelled, not left running")
    }

    func testCancelledForegroundCheckFailsInsteadOfAsking() async {
        let (router, control, approvals) = makeRouter()
        control.hangingMethods = ["paneForegroundCommand"]
        let task = Task { await router.handle(self.call("run_command", #"{"command":"ls"}"#)) }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        let reply = await task.value
        XCTAssertEqual(reply, failure("run_command was cancelled."))
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testCallFromAnEndedConversationIsRefused() async {
        for answer in ["zsh", "vim"] {
            let (router, control, approvals) = makeRouter()
            var conversation = 1
            router.currentConversation = { conversation }
            let gate = AgentTestGate()
            control.foregroundAnswer = { await gate.wait(); return answer }
            let task = Task { await router.handle(self.call("run_command", #"{"command":"ls"}"#)) }
            let reached = await gate.reached()
            XCTAssertTrue(reached)
            conversation = 2
            gate.open()
            let reply = await task.value
            XCTAssertEqual(reply, failure("The conversation has ended."), answer)
            XCTAssertTrue(approvals.pending.isEmpty, answer)
            XCTAssertTrue(control.calls.isEmpty, answer)
        }
    }

    /// The live check asks about a pane by id; once another session is on screen, that id can name another pane.
    func testAllowlistedRunCommandIsRefusedWhenTheSessionSwitchesDuringTheLiveCheck() async {
        for answer in ["zsh", "vim"] {
            let (router, control, approvals) = makeRouter()
            let gate = AgentTestGate()
            control.foregroundAnswer = { await gate.wait(); return answer }
            let task = Task { await router.handle(self.call("run_command", #"{"command":"ls"}"#)) }
            let reached = await gate.reached()
            XCTAssertTrue(reached)
            switchSession(control, to: "logs")
            gate.open()
            let reply = await task.value
            XCTAssertEqual(reply, failure("You switched sessions while this was waiting. Ask again."), answer)
            XCTAssertTrue(approvals.pending.isEmpty, answer)
            XCTAssertTrue(control.calls.isEmpty, answer)
        }
    }

    func testNoConversationRefusesEveryCall() async {
        let (router, control, approvals) = makeRouter()
        router.currentConversation = { VoiceMuxToolRouter.noConversation }
        let read = await router.handle(call("get_screen_state"))
        XCTAssertEqual(read, failure("The conversation has ended."))
        let act = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "p"))
        XCTAssertEqual(act, failure("The conversation has ended."))
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testRequestsCarryTheirConversation() async throws {
        let (router, control, approvals) = makeRouter()
        var conversation = 7
        router.currentConversation = { conversation }
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "p"))
        let request = try XCTUnwrap(approvals.resolve(id: "p", approved: true))
        XCTAssertEqual(request.conversation, 7)
        conversation = 8
        let reply = await router.execute(request)
        XCTAssertEqual(reply, failure("The conversation has ended."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testWrongTypePaneArgumentIsAnArgumentError() async {
        let (router, control, approvals) = makeRouter()
        for (name, json) in [
            ("run_command", #"{"command":"ls","pane":3}"#),
            ("type_text", #"{"text":"x","pane":true}"#),
            ("send_keys", #"{"keys":["Enter"],"pane":["%3"]}"#),
        ] {
            let reply = await router.handle(call(name, json))
            XCTAssertEqual(reply, failure("pane must be a string."), name)
        }
        XCTAssertTrue(approvals.pending.isEmpty)
        XCTAssertTrue(control.calls.isEmpty, "never falls back to the focused pane")
    }

    func testOtherToolApprovedTooLateDoesNotRun() async throws {
        let (router, control, approvals) = makeRouter()
        let queuedRequest = await queued(router, approvals, "close_pane", #"{"pane":"%3"}"#, elapsed: .seconds(200))
        let request = try XCTUnwrap(queuedRequest)
        let reply = await router.execute(request)
        XCTAssertEqual(reply, failure("close_pane was approved too late to finish within the agent's time limit, so it didn't run. Ask again if it's still wanted."))
        XCTAssertTrue(control.calls.isEmpty)
    }

    func testApprovedCallTimesOutAtWhatIsLeft() async throws {
        let (router, control, approvals) = makeRouter(timeouts: AgentToolTimeouts(standard: .seconds(20), long: .seconds(7)))
        control.hangingMethods = ["runCommand"]
        let queuedRequest = await queued(router, approvals, "run_command", #"{"command":"make"}"#, elapsed: .milliseconds(1_900))
        let request = try XCTUnwrap(queuedRequest)
        let clock = ContinuousClock()
        let elapsed = await clock.measure { _ = await router.execute(request) }
        XCTAssertLessThan(elapsed, .seconds(6), "stopped at the 5.1 seconds left, not a fresh limit")
    }

    func testEveryToolsOutputIsScrubbed() async {
        let (router, control, _) = makeRouter(redactor: MarkingRedactor())
        guard case .terminal(var state) = control.screenValue else { return XCTFail() }
        state.windows[0].name = "SECRET"
        state.panes[0].path = "/home/SECRET"
        state.panes[1].command = "vim SECRET"
        control.screenValue = .terminal(state)
        let reply = await router.handle(call("get_screen_state"))
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertFalse(json.contains("SECRET"), json)
        control.errors["focusWindow"] = AgentControlError.failed("No window SECRET")
        let error = await router.handle(call("focus_window", #"{"window":"1"}"#))
        XCTAssertEqual(error, failure("No window [redacted]"))
    }

    func testOpenSessionNotShownInTimeSaysSo() async {
        let (router, control, _) = makeRouter()
        control.openSessionShown = false
        let reply = await router.handle(call("open_session", #"{"server":"mac-mini","session":"logs"}"#))
        guard case .result(let json) = reply else { return XCTFail("\(reply)") }
        XCTAssertTrue(json.contains(#""ok":false"#), json)
        XCTAssertTrue(json.contains(#""message":"logs didn't open in time. It may still be connecting. Call get_screen_state to check before calling open_session again.""#), json)
    }

    func testNewWindowAndSplitPaneReturnOk() async {
        let (router, _, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true))
        let window = await router.handle(call("new_window"))
        XCTAssertEqual(window, .result(#"{"ok":true}"#))
        let split = await router.handle(call("split_pane", #"{"direction":"down"}"#))
        XCTAssertEqual(split, .result(#"{"ok":true}"#))
    }

    // MARK: Activity

    func testRouterBeginsBeforeHandlerAndEndsAfter() async {
        let (router, control, _) = makeRouter()
        var order: [String] = []
        control.onCall = { _ in
            if router.activity.actions.contains(where: { $0.id == "r1" && $0.endedAt == nil }) { order.append("begin") }
            order.append("handler")
        }
        _ = await router.handle(call("read_pane", #"{"lines":5}"#, id: "r1"))
        if router.activity.actions.contains(where: { $0.id == "r1" && $0.endedAt != nil }) { order.append("end") }
        XCTAssertEqual(order, ["begin", "handler", "end"])
        XCTAssertEqual(router.activity.actions.first?.tool, "read_pane")
        XCTAssertEqual(router.activity.actions.first?.verb, "reading")
        XCTAssertEqual(router.activity.actions.first?.outcome, .succeeded)
    }

    func testFailedToolEndsWithFailedOutcome() async {
        let (router, control, _) = makeRouter()
        control.errors["focusWindow"] = SomeError()
        let reply = await router.handle(call("focus_window", #"{"window":"1"}"#, id: "f1"))
        XCTAssertEqual(reply, failure("The pipe broke."))
        XCTAssertEqual(router.activity.actions.map(\.id), ["f1"])
        XCTAssertEqual(router.activity.actions.first?.outcome, .failed)
        XCTAssertEqual(router.activity.actions.first?.target.window, "@2")
    }

    func testTimedOutToolEndsWithFailedOutcome() async {
        let (router, control, _) = makeRouter(timeouts: AgentToolTimeouts(standard: .milliseconds(50)))
        control.hangingMethods = ["readPane"]
        _ = await router.handle(call("read_pane", id: "t1"))
        XCTAssertEqual(router.activity.actions.first?.outcome, .failed)
        XCTAssertNotNil(router.activity.actions.first?.endedAt)
    }

    func testNoActionForReadOnlyListTools() async {
        let (router, _, _) = makeRouter()
        for name in ["list_servers", "get_screen_state", "get_settings"] {
            _ = await router.handle(call(name, id: name))
        }
        _ = await router.handle(call("list_sessions", #"{"server":"mac-mini"}"#, id: "list_sessions"))
        XCTAssertEqual(router.activity.actions, [])
    }

    func testCallsRefusedBeforeTheyRunReportNothing() async {
        let (router, _, _) = makeRouter()
        _ = await router.handle(call("no_such_tool"))
        _ = await router.handle(call("read_pane", #"{"pane":3}"#))
        router.currentConversation = { VoiceMuxToolRouter.noConversation }
        _ = await router.handle(call("read_pane"))
        XCTAssertEqual(router.activity.actions, [])
    }

    func testFocusedPaneResolvedToActualID() async {
        let (router, _, _) = makeRouter()
        _ = await router.handle(call("read_pane", id: "r1"))
        XCTAssertEqual(
            router.activity.actions.first?.target,
            AgentActionTarget(
                server: "mac-mini", session: "work", window: "@1", pane: "%3", paneCommand: "zsh", panePath: "/tmp",
                windowIndex: 0, windowName: "shell"))
    }

    /// VoiceOver reads the detail out, so a secret in the command is scrubbed first.
    func testActionDetailIsRedacted() async {
        let (router, _, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true), redactor: MarkingRedactor())
        _ = await approveAndRun(router, call("run_command", #"{"command":"export TOKEN=SECRET"}"#, id: "c1"))
        XCTAssertEqual(router.activity.actions.first?.detail, "export TOKEN=[redacted]")
    }

    /// A token that runs past the cut is redacted whole: cut first, what is left of it is too short to match.
    func testATokenCrossingTheDetailLimitIsRedactedBeforeTheCut() async {
        let (router, _, _) = makeRouter(policy: AgentApprovalPolicy(typeFreely: true), redactor: AgentSecretRedactor())
        let prefix = String(repeating: "a", count: AgentActionVerb.detailLimit - 20) + " "
        let token = "ghp_" + String(repeating: "Z", count: 36)
        XCTAssertLessThan(prefix.count, AgentActionVerb.detailLimit)
        XCTAssertGreaterThan(prefix.count + token.count, AgentActionVerb.detailLimit)
        _ = await approveAndRun(router, call("run_command", #"{"command":"\#(prefix)\#(token)"}"#, id: "c1"))
        let detail = router.activity.actions.first?.detail ?? ""
        XCTAssertFalse(detail.contains("ghp_"), detail)
        XCTAssertFalse(detail.contains("ZZZZ"), detail)
        XCTAssertTrue(detail.contains("[redacted]"), detail)
    }

    func testApprovedToolReportsWhenExecutedNotWhenRequested() async throws {
        let (router, control, approvals) = makeRouter()
        let reply = await router.handle(call("type_text", #"{"text":"ls"}"#, id: "a1"))
        XCTAssertEqual(reply, .pending)
        XCTAssertEqual(router.activity.actions, [], "nothing runs while it waits")
        // Focus moves while the user decides; the action names the pane it was approved for.
        guard case .terminal(var state) = control.screenValue else { return XCTFail() }
        state.focusedPane = "%4"
        control.screenValue = .terminal(state)
        _ = await router.resolveApproval(id: "a1", approved: true)
        XCTAssertEqual(router.activity.actions.map(\.id), ["a1"])
        XCTAssertEqual(router.activity.actions.first?.verb, "typing")
        XCTAssertEqual(router.activity.actions.first?.target.pane, "%3")
        XCTAssertEqual(router.activity.actions.first?.outcome, .succeeded)
        XCTAssertTrue(approvals.pending.isEmpty)
    }

    func testDeclinedToolReportsNothing() async {
        let (router, _, _) = makeRouter()
        _ = await router.handle(call("close_pane", #"{"pane":"%3"}"#, id: "d1"))
        _ = await router.resolveApproval(id: "d1", approved: false)
        XCTAssertEqual(router.activity.actions, [])
    }

    func testCallsInTheConversationSourceTheyArriveWithAreRouted() async {
        let (router, control, _) = makeRouter()
        router.currentConversation = { VoiceMuxToolRouter.noConversation }
        control.paneText = AgentPaneText(pane: "%3", text: "ok", truncated: false)
        let reply = await router.handle(call("read_pane", #"{"lines":4}"#), conversation: { 3 })
        XCTAssertEqual(reply, .result(#"{"pane":"%3","text":"ok","truncated":false}"#))
        let refused = await router.handle(call("read_pane"), conversation: { VoiceMuxToolRouter.noConversation })
        XCTAssertEqual(refused, failure("The conversation has ended."))
    }
}
