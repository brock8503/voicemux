import XCTest
@testable import VoiceMux

/// The titles a card shows when the call names nothing to put in them, next to `AgentApprovalCopyTests`' named ones.
@MainActor final class AgentApprovalCopyFallbackTests: XCTestCase {
    private static let screen = AgentScreenState.terminal(AgentTerminalState(
        server: "mac-mini", session: "work", backend: .tmux,
        windows: [AgentWindowSummary(id: "@3", index: 2, name: "server", active: true)],
        focusedWindow: "@3", focusedPane: "%3",
        panes: [AgentPaneSummary(id: "%3", window: "@3", command: "zsh", path: "/tmp", active: true)]
    ))

    private func title(_ tool: String, _ json: String = "{}", target: AgentApprovalTarget? = nil) -> String {
        let request = AgentApprovalRequest(
            id: "t1", toolName: tool, title: "router title", detail: "", target: target, scope: nil, isMCP: false,
            call: AgentToolCall(id: "t1", name: tool, arguments: Data(json.utf8), expectsResponse: true)
        )
        return AgentApprovalCopy.title(for: request, screen: Self.screen)
    }

    func testToolsWithoutANameSayWhatTheyDo() {
        XCTAssertEqual(title("run_shortcut"), "Run a shortcut")
        XCTAssertEqual(title("close_pane"), "Close the pane")
        XCTAssertEqual(title("kill_session"), "Kill a session")
        XCTAssertEqual(title("disconnect"), "Disconnect from this session")
        XCTAssertEqual(title("new_window"), "Create a window")
    }

    /// Without a pinned window on screen, the card names the window the call asks for, as the screen resolves it.
    func testAWindowToolWithoutAPinnedWindowNamesTheOneItAsksFor() {
        XCTAssertEqual(title("rename_window", #"{"window":"2","name":"api"}"#), "Rename window 2:server")
        XCTAssertEqual(title("close_window", #"{"window":"2"}"#, target: .window("@9")), "Close window 2:server")
        XCTAssertEqual(title("close_window", #"{"window":"gone"}"#), "Close window gone")
        XCTAssertEqual(title("close_window"), "Close window")
    }

    func testNamesAreEscaped() {
        XCTAssertEqual(title("kill_session", #"{"session":"a\nb"}"#), "Kill session a\\nb")
    }

    func testArgumentsThatArentJSONFallBackToTheUnnamedTitle() {
        XCTAssertEqual(title("close_pane", "not json"), "Close the pane")
        XCTAssertEqual(title("type_text", "not json"), "Type into the terminal")
    }
}
