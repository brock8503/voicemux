import XCTest
@testable import VoiceMux

/// The agent may name a pane `3` or ` %3`, as app control accepts; the screen lists `%3`. The router reads them
/// as the same pane, so an approval is pinned to it and it still exists when the user approves.
@MainActor
final class VoiceMuxToolRouterPaneIDTests: XCTestCase {
    private var control = FakeVoiceMuxAppControl()
    private var approvals = AgentApprovalCenter()

    private func makeRouter() -> VoiceMuxToolRouter {
        control = FakeVoiceMuxAppControl()
        control.screenValue = .terminal(AgentTerminalState(
            server: "mac-mini", session: "work", backend: .tmux,
            windows: [AgentWindowSummary(id: "@1", index: 0, name: "shell", active: true)],
            focusedWindow: "@1", focusedPane: "%4",
            panes: [
                AgentPaneSummary(id: "%3", window: "@1", command: "zsh", path: "/tmp", active: false),
                AgentPaneSummary(id: "%4", window: "@1", command: "vim", path: "/tmp", active: true)
            ]
        ))
        approvals = AgentApprovalCenter()
        return VoiceMuxToolRouter(
            control: control, policy: AgentApprovalPolicy(), approvals: approvals, redactor: AgentSecretRedactor()
        )
    }

    func testAPaneNamedWithoutItsPercentIsApprovedAndRun() async {
        for named in ["3", " %3", "%3"] {
            let router = makeRouter()
            let call = AgentToolCall(
                id: "t", name: "type_text", arguments: Data(#"{"text":"yes","submit":true,"pane":"\#(named)"}"#.utf8),
                expectsResponse: true
            )
            let reply = await router.handle(call)
            XCTAssertEqual(reply, .pending, named)
            XCTAssertEqual(approvals.pending.first?.target, .pane("%3"), named)
            let approved = await router.resolveApproval(id: "t", approved: true)
            XCTAssertEqual(approved, .result(#"{"ok":true}"#), named)
            XCTAssertEqual(control.calls, ["typeText(yes, submit: true, pane: %3)"], named)
        }
    }

    func testAPaneNameThatIsNoNumberIsLeftAsSent() throws {
        let arguments = try AgentToolArguments(Data(#"{"pane":"vim"}"#.utf8)).withCanonicalPane()
        XCTAssertEqual(try arguments.stringIfPresent("pane"), "vim")
    }
}
