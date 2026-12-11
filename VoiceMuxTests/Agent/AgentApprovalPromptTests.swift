import XCTest
@testable import VoiceMux

private struct IdentityRedactor: AgentOutputRedacting {
    func scrub(_ text: String) -> String { text }
}

/// The approval prompt `VoiceMuxToolRouter` builds for each tool that asks first: its title, the detail the card
/// shows and the pane or window it is pinned to.
@MainActor
final class AgentApprovalPromptTests: XCTestCase {
    private struct Prompt: Equatable {
        let title: String
        let detail: String
        let target: AgentApprovalTarget?
    }

    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true)],
        focusedWindow: "@1", focusedPane: "%3",
        panes: [
            AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: true),
            AgentPaneSummary(id: "%4", window: "@1", command: "vim", path: "/tmp", active: false)
        ]
    ))

    private func prompt(_ tool: String, _ json: String) async -> Prompt? {
        let control = FakeVoiceMuxAppControl()
        control.screenValue = Self.screen
        let approvals = AgentApprovalCenter()
        let router = VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(fullControlEnabled: true), approvals: approvals,
            redactor: IdentityRedactor(), timeouts: AgentToolTimeouts()
        )
        let reply = await router.handle(
            AgentToolCall(id: "c", name: tool, arguments: Data(json.utf8), expectsResponse: true)
        )
        XCTAssertEqual(reply, .pending, tool)
        return approvals.pending.last.map { Prompt(title: $0.title, detail: $0.detail, target: $0.target) }
    }

    func testEachToolsPrompt() async {
        // Each call is the tool, a space, and its arguments.
        let cases: [(String, Prompt)] = [
            (#"type_text {"text":"ls","submit":true}"#,
             Prompt(title: "Type text and press Enter", detail: "ls", target: .pane("%3"))),
            (#"type_text {"text":"ls"}"#, Prompt(title: "Type text", detail: "ls", target: .pane("%3"))),
            (#"send_keys {"keys":["C-c"]}"#, Prompt(title: "Send keys", detail: "C-c", target: .pane("%3"))),
            (#"run_command {"command":"make"}"#, Prompt(title: "Run command", detail: "make", target: .pane("%3"))),
            (#"new_window {"name":"api"}"#, Prompt(title: "Create a window", detail: "api", target: nil)),
            ("new_window {}", Prompt(title: "Create a window", detail: "", target: nil)),
            (#"split_pane {"direction":"down"}"#, Prompt(title: "Split the pane", detail: "down", target: .pane("%3"))),
            (#"run_shortcut {"name":"build"}"#, Prompt(title: "Run shortcut", detail: "build", target: .pane("%3"))),
            (#"update_settings {"font_size":14}"#,
             Prompt(title: "Change terminal settings", detail: "Font size 14", target: nil)),
            (#"close_pane {"pane":"%4"}"#, Prompt(title: "Close pane", detail: "%4", target: .pane("%4"))),
            (#"close_window {"window":"shell"}"#,
             Prompt(title: "Close window", detail: #"0 "shell" (@1)"#, target: .window("@1"))),
            (#"rename_window {"window":"0","name":"api"}"#,
             Prompt(title: "Rename window", detail: #"0 "shell" (@1) → "api""#, target: .window("@1"))),
            (#"kill_session {"session":"old"}"#, Prompt(title: "Kill session", detail: "old", target: nil)),
            ("disconnect {}", Prompt(title: "Disconnect", detail: "The session on screen", target: nil)),
            (#"tmux {"args":["list-windows"]}"#, Prompt(title: "Run tmux command", detail: "list-windows", target: nil))
        ]
        for (call, expected) in cases {
            let parts = call.split(separator: " ", maxSplits: 1).map(String.init)
            let actual = await prompt(parts[0], parts[1])
            XCTAssertEqual(actual, expected, call)
        }
    }
}
