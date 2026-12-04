import XCTest
@testable import VoiceMux

@MainActor final class AgentApprovalCopyTests: XCTestCase {
    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [
            AgentWindowSummary(id: "@1", index: 1, name: "zsh", active: false),
            AgentWindowSummary(id: "@3", index: 2, name: "server", active: true),
        ],
        focusedWindow: "@3", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@3", command: "zsh", path: "/Users/kim/svc/api", active: true)]
    ))

    private func request(
        _ tool: String,
        _ arguments: [String: Any] = [:],
        detail: String = "",
        target: AgentApprovalTarget? = nil,
        isMCP: Bool = false
    ) -> AgentApprovalRequest {
        let data = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AgentApprovalRequest(
            id: "t1", toolName: tool, title: "router title", detail: detail, target: target,
            scope: nil, isMCP: isMCP,
            call: AgentToolCall(id: "t1", name: tool, arguments: data, expectsResponse: true)
        )
    }

    private func assertCopy(
        _ request: AgentApprovalRequest,
        title: String,
        verb: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(AgentApprovalCopy.title(for: request, screen: Self.screen), title, file: file, line: line)
        XCTAssertEqual(AgentApprovalCopy.confirmVerb(for: request), verb, file: file, line: line)
    }

    // MARK: Act tools

    func testTypeText() {
        assertCopy(request("type_text", ["text": "ls"]), title: "Type into the terminal", verb: "Type")
        assertCopy(
            request("type_text", ["text": "ls", "submit": true]),
            title: "Type into the terminal and press Return",
            verb: "Type"
        )
    }

    func testSendKeys() {
        assertCopy(request("send_keys", ["keys": ["C-c"]]), title: "Send keys to the terminal", verb: "Send")
    }

    func testRunCommand() {
        assertCopy(request("run_command", ["command": "make serve ENV=staging"]), title: "Run a command", verb: "Run")
    }

    func testNewWindow() {
        assertCopy(request("new_window"), title: "Create a window", verb: "Create")
        assertCopy(request("new_window", ["name": "tests"]), title: "Create window tests", verb: "Create")
    }

    func testSplitPane() {
        assertCopy(request("split_pane", ["direction": "right"]), title: "Split the pane", verb: "Split")
    }

    func testRenameWindow() {
        assertCopy(
            request("rename_window", ["window": "2", "name": "api"], target: .window("@3")),
            title: "Rename window 2:server",
            verb: "Rename"
        )
    }

    func testRunShortcut() {
        assertCopy(request("run_shortcut", ["name": "deploy"]), title: "Run shortcut deploy", verb: "Run")
    }

    func testUpdateSettings() {
        assertCopy(request("update_settings", ["theme": "dracula"]), title: "Change terminal settings", verb: "Change")
    }

    // MARK: Destructive tools

    func testClosePane() {
        assertCopy(request("close_pane", ["pane": "%3"], target: .pane("%3")), title: "Close pane %3", verb: "Close")
    }

    func testCloseWindow() {
        assertCopy(
            request("close_window", ["window": "2"], target: .window("@3")),
            title: "Close window 2:server",
            verb: "Close"
        )
    }

    func testCloseWindowNamesTheWindowItWasPinnedToEvenWhenTheArgumentSaysOtherwise() {
        // The router pins the window when the call is queued; the card names that one.
        assertCopy(
            request("close_window", ["window": "zsh"], target: .window("@3")),
            title: "Close window 2:server",
            verb: "Close"
        )
    }

    func testKillSession() {
        assertCopy(request("kill_session", ["session": "logs"]), title: "Kill session logs", verb: "Kill")
    }

    func testDisconnect() {
        assertCopy(request("disconnect", ["session": "logs"]), title: "Disconnect from logs", verb: "Disconnect")
        assertCopy(request("disconnect"), title: "Disconnect from this session", verb: "Disconnect")
    }

    func testTmux() {
        assertCopy(request("tmux", ["args": ["kill-pane"]]), title: "Run a tmux command", verb: "Run")
    }

    func testEveryActAndDestructiveToolHasItsOwnCopy() {
        let tools = VoiceMuxToolCatalog.all(fullControl: true).filter { $0.tier == .act || $0.tier == .destructive }
        XCTAssertFalse(tools.isEmpty)
        for tool in tools {
            let request = request(tool.name)
            XCTAssertNotEqual(AgentApprovalCopy.title(for: request, screen: Self.screen), "router title", tool.name)
            XCTAssertNotEqual(AgentApprovalCopy.confirmVerb(for: request), AgentApprovalCopy.fallbackVerb, tool.name)
        }
    }

    func testAnUnknownToolFallsBackToTheRoutersTitle() {
        assertCopy(request("mystery"), title: "router title", verb: AgentApprovalCopy.fallbackVerb)
    }

    // MARK: Escaping

    func testNamesInTheTitleAreEscaped() {
        assertCopy(request("kill_session", ["session": "lo\ngs\u{1B}"]), title: "Kill session lo\\ngs\\u{1B}", verb: "Kill")
        let screen = AgentScreenState.terminal(AgentTerminalState(
            server: "m", session: "s", backend: .tmux,
            windows: [AgentWindowSummary(id: "@3", index: 2, name: "a\rb", active: true)],
            focusedWindow: "@3", focusedPane: nil, panes: []
        ))
        let close = request("close_window", ["window": "2"], target: .window("@3"))
        XCTAssertEqual(AgentApprovalCopy.title(for: close, screen: screen), "Close window 2:a\\rb")
    }

    /// A card names the window to close once: in its title, when the title could name it, else in its detail.
    func testACloseWindowCardNamesTheWindowOnce() {
        let detail = "\"server\" (@3)"
        XCTAssertEqual(
            AgentApprovalCopy.shownDetail(toolName: "close_window", title: "Close window 2:server", detail: detail), "")
        XCTAssertEqual(AgentApprovalCopy.shownDetail(toolName: "close_window", title: "Close window", detail: detail), detail)
        XCTAssertEqual(
            AgentApprovalCopy.shownDetail(toolName: "run_command", title: "Run a command", detail: "make"), "make")
    }

    // MARK: Location

    func testLocationOfAPaneNamesItsWindowAndDirectory() {
        let run = request("run_command", ["command": "make"], target: .pane("%3"))
        XCTAssertEqual(AgentApprovalCopy.location(for: run, screen: Self.screen), "in 2:server · ~/svc/api")
    }

    func testLocationOfAWindowNamesTheSession() {
        let close = request("close_window", ["window": "2"], target: .window("@3"))
        XCTAssertEqual(AgentApprovalCopy.location(for: close, screen: Self.screen), "in work on mac-mini")
    }

    func testLocationOfASessionToolNamesItsTargetSession() {
        XCTAssertEqual(AgentApprovalCopy.location(for: request("kill_session", ["session": "logs"]), screen: Self.screen), "session logs on mac-mini")
        XCTAssertEqual(AgentApprovalCopy.location(for: request("disconnect", ["session": "logs"]), screen: Self.screen), "session logs on mac-mini")
        XCTAssertEqual(
            AgentApprovalCopy.location(for: request("kill_session", ["session": "work"]), screen: Self.screen), "session work on mac-mini",
            "kill_session names its target even when it is the session on screen")
        XCTAssertNil(AgentApprovalCopy.location(for: request("kill_session", ["session": "logs"]), screen: .home))
    }

    func testLocationOfADisconnectWithoutASessionNamesThePinnedSession() {
        let disconnect = request("disconnect")
        XCTAssertEqual(AgentApprovalCopy.location(for: disconnect, screen: Self.screen), "on mac-mini")
        let pinned = AgentApprovalRequest(
            id: disconnect.id, toolName: disconnect.toolName, title: disconnect.title, detail: disconnect.detail, target: nil,
            scope: AgentApprovalScope(server: "mac-mini", session: "work"), isMCP: false, call: disconnect.call
        )
        XCTAssertEqual(AgentApprovalCopy.location(for: pinned, screen: Self.screen), "in work on mac-mini")
    }

    func testLocationOfAToolWhoseSessionArgumentDiffersNamesThatSession() {
        let other = request("mystery", ["session": "logs"])
        XCTAssertEqual(AgentApprovalCopy.location(for: other, screen: Self.screen), "session logs on mac-mini")
        let same = request("mystery", ["session": "work"])
        XCTAssertEqual(AgentApprovalCopy.location(for: same, screen: Self.screen), "on mac-mini", "the shown session is not named twice")
    }

    func testTargetSessionInTheLocationIsEscaped() {
        XCTAssertEqual(
            AgentApprovalCopy.location(for: request("kill_session", ["session": "lo\ngs"]), screen: Self.screen),
            "session lo\\ngs on mac-mini")
    }

    func testLocationOfAPinnedRequestNamesItsSession() {
        let pinned = AgentApprovalScope(server: "mac-mini", session: "work")
        let kill = request("kill_session", ["session": "logs"])
        let killPinned = AgentApprovalRequest(
            id: kill.id, toolName: kill.toolName, title: kill.title, detail: kill.detail, target: nil, scope: pinned,
            isMCP: false, call: kill.call
        )
        XCTAssertEqual(AgentApprovalCopy.location(for: killPinned, screen: Self.screen), "session logs on mac-mini", "the target, not the pinned session")
        let close = request("close_window", ["window": "2"], target: .window("@3"))
        let closePinned = AgentApprovalRequest(
            id: close.id, toolName: close.toolName, title: close.title, detail: close.detail, target: close.target,
            scope: AgentApprovalScope(server: "mac-mini", session: "build"), isMCP: false, call: close.call
        )
        XCTAssertEqual(AgentApprovalCopy.location(for: closePinned, screen: Self.screen), "in build on mac-mini")
    }

    private func hostRequest(_ tool: String, _ arguments: JSONValue, server: String? = "mac-mini") -> AgentApprovalRequest {
        let call = AgentToolCall(id: "t9", name: tool, arguments: arguments.jsonData, expectsResponse: true)
        return .hostServer(AgentMCPApproval(call: call), conversation: 3, serverName: server)
    }

    /// The tmux target the call names and the host server's name from Settings, not the screen, say where an
    /// MCP call acts.
    func testLocationOfAnMCPRequestNamesItsTargetAndTheHostServer() {
        let run = hostRequest("host_run", .object(["target": .string("work:1"), "command": .string("ls")]))
        XCTAssertEqual(AgentApprovalCopy.location(for: run, screen: Self.screen), "in work:1 on mac-mini via host server")
        XCTAssertEqual(AgentApprovalCopy.location(for: run, screen: .home), "in work:1 on mac-mini via host server")
        let keys = hostRequest("host_send_keys", .object(["target": .string("%4"), "keys": .array([.string("q")])]))
        XCTAssertEqual(AgentApprovalCopy.location(for: keys, screen: Self.screen), "in %4 on mac-mini via host server")
        let window = hostRequest("host_new_window", .object(["session": .string("build")]))
        XCTAssertEqual(AgentApprovalCopy.location(for: window, screen: Self.screen), "in build on mac-mini via host server")
    }

    /// With no host server name in Settings the card says only "via host server".
    func testLocationOfAnMCPRequestWithoutAServerName() {
        let run = hostRequest("host_run", .object(["target": .string("work:1"), "command": .string("ls")]), server: nil)
        XCTAssertEqual(AgentApprovalCopy.location(for: run, screen: Self.screen), "in work:1 via host server")
        let untargeted = hostRequest("host_run", .object(["command": .string("ls")]), server: nil)
        XCTAssertEqual(AgentApprovalCopy.location(for: untargeted, screen: Self.screen), "via host server")
        XCTAssertEqual(AgentApprovalCopy.location(for: request("mystery", isMCP: true), screen: Self.screen), "via host server")
    }

    func testLocationOfAnMCPRequestEscapesTargetAndServer() {
        let spoof = hostRequest("host_run", .object(["target": .string("w\u{202E}1"), "command": .string("ls")]), server: "a\nb")
        XCTAssertEqual(AgentApprovalCopy.location(for: spoof, screen: Self.screen), "in w\\u{202E}1 on a\\nb via host server")
    }

    func testHostToolsAreTitledInPlainWords() {
        let run = hostRequest("host_run", .object(["target": .string("work:1"), "command": .string("make deploy")]))
        assertCopy(run, title: "Run a command on the host", verb: "Run")
        XCTAssertEqual(run.detail, "make deploy")
        let keys = hostRequest("host_send_keys", .object(["target": .string("%1"), "keys": .array([.string("q"), .string("Enter")])]))
        assertCopy(keys, title: "Type into a host pane", verb: "Send")
        XCTAssertEqual(keys.detail, "\"q\" [Enter]")
        let window = hostRequest("host_new_window", .object(["session": .string("work"), "name": .string("logs")]))
        assertCopy(window, title: "Open a host window", verb: "Open")
        XCTAssertEqual(window.detail, "logs")
        XCTAssertEqual(hostRequest("host_new_window", .object(["session": .string("work")])).detail, "New window")
        assertCopy(hostRequest("host_other", .object([:])), title: "Use host_other on the host", verb: "Allow")
    }

    func testHostRequestIsNamespacedAndUntargeted() {
        let run = hostRequest("host_run", .object(["command": .string("ls")]))
        XCTAssertEqual(run.id, "mcp:t9")
        XCTAssertEqual(run.call.id, "t9")
        XCTAssertTrue(run.isMCP)
        XCTAssertNil(run.target, "nothing to outline")
        XCTAssertNil(run.scope)
        XCTAssertEqual(run.conversation, 3)
    }

    func testHostRequestDetailIsRedactedAndEscaped() {
        let run = hostRequest("host_run", .object(["command": .string("aws_secret_access_key = wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")]))
        XCTAssertEqual(run.detail, "aws_secret_access_key = [redacted]")
        let keys = hostRequest("host_send_keys", .object(["keys": .array([.string("token ghp_abcdefghijklmnopqrstuvwxyz0123456789")])]))
        XCTAssertEqual(keys.detail, "\"token [redacted]\"")
        let escaped = hostRequest("host_run", .object(["command": .string("printf x\u{202E}y")]))
        XCTAssertEqual(escaped.detail, "printf x\\u{202E}y")
        let escapedKeys = hostRequest("host_send_keys", .object(["keys": .array([.string("printf x\u{202E}y\n")])]))
        XCTAssertEqual(escapedKeys.detail, "\"printf x\\u{202E}y\\n\"")
    }

    /// The server sends key names as keys and types other items with nothing between them, so the card shows
    /// which is which: these keys run two commands.
    func testHostSendKeysDetailTellsKeysFromText() {
        let keys = hostRequest("host_send_keys", .object(["target": .string("%1"), "keys": .array(
            ["echo", "Enter", "rm -rf ~", "Enter"].map(JSONValue.string))]))
        XCTAssertEqual(keys.detail, "\"echo\" [Enter] \"rm -rf ~\" [Enter]")
        let other = hostRequest("host_send_keys", .object(["keys": .array(
            ["C-c", "C-m", "[Enter]", "say \"hi\"", "a\\b", "enter", "F12", "M-x"].map(JSONValue.string))]))
        XCTAssertEqual(other.detail, "[C-c] [C-m] \"[Enter]\" \"say \\\"hi\\\"\" \"a\\\\b\" \"enter\" [F12] [M-x]")
    }

    /// The vectors in `tools/voicemux-mcp/test/key-name-vectors.json`, which the host server's `isKeyName` passes too.
    func testKeyNamesMatchTheHostServer() throws {
        struct Vectors: Decodable { let keys: [String]; let text: [String] }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "key-name-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(vectors.keys.count, 20, "the bundle holds the host server's vectors")
        for key in vectors.keys { XCTAssertTrue(AgentHostKeys.isKeyName(key), key) }
        for text in vectors.text { XCTAssertFalse(AgentHostKeys.isKeyName(text), text) }
    }

    func testHomeDirectoriesAreShortened() {
        XCTAssertEqual(AgentApprovalCopy.abbreviatingHome("/Users/kim/svc/api"), "~/svc/api")
        XCTAssertEqual(AgentApprovalCopy.abbreviatingHome("/home/kim"), "~")
        XCTAssertEqual(AgentApprovalCopy.abbreviatingHome("/root/x"), "~/x")
        XCTAssertEqual(AgentApprovalCopy.abbreviatingHome("/var/log"), "/var/log")
    }
}
