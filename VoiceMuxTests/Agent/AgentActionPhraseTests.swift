import XCTest
@testable import VoiceMux

/// What `AgentActionPhrase` says for each tool the terminal shows, done and failed, and with and without the
/// detail and the window it may have.
final class AgentActionPhraseTests: XCTestCase {
    /// Pane %3 in window 2, named srv.
    private static let pane = AgentActionTarget(
        server: "mac-mini", session: "work", window: "@1", pane: "%3", paneCommand: nil, panePath: nil,
        windowIndex: 2, windowName: "srv")
    private static let window = AgentActionTarget(
        server: "mac-mini", session: "work", window: "@1", pane: nil, paneCommand: nil, panePath: nil,
        windowIndex: 2, windowName: "srv")
    private static let session = AgentActionTarget(
        server: "mac-mini", session: "work", window: nil, pane: nil, paneCommand: nil, panePath: nil)

    private func action(
        _ tool: String, _ target: AgentActionTarget, verb: String = "", detail: String? = nil,
        failed: Bool = false
    ) -> AgentAction {
        AgentAction(
            id: "c", tool: tool, verb: verb, target: target, startedAt: .now, endedAt: .now,
            outcome: failed ? .failed : .succeeded, detail: detail)
    }

    func testEachToolIsSaidInThePast() {
        let cases: [(AgentAction, String)] = [
            (action("read_pane", Self.pane), "Agent read pane %3 in window 2"),
            (action("read_pane", Self.session), "Agent read a pane"),
            (action("type_text", Self.pane), "Agent typed in window 2"),
            (action("send_keys", Self.pane), "Agent sent keys in window 2"),
            (action("run_command", Self.pane, detail: "ls"), "Agent ran ls in window 2"),
            (action("run_command", Self.pane), "Agent ran a command in window 2"),
            (action("run_shortcut", Self.pane, detail: "build"), "Agent ran shortcut build in window 2"),
            (action("run_shortcut", Self.session), "Agent ran a shortcut in session work"),
            (action("tmux", Self.pane, detail: "list-windows"), "Agent ran tmux list-windows"),
            (action("tmux", Self.pane), "Agent ran tmux"),
            (action("split_pane", Self.pane), "Agent split pane %3 in window 2"),
            (action("zoom_pane", Self.pane, verb: "zoomed"), "Agent zoomed pane %3 in window 2"),
            (action("zoom_pane", Self.pane, verb: "unzoomed"), "Agent unzoomed pane %3 in window 2"),
            (action("focus_pane", Self.pane), "Agent focused pane %3 in window 2"),
            (action("close_pane", Self.pane), "Agent closed pane %3 in window 2"),
            (action("focus_window", Self.window), "Agent focused window 2:srv"),
            (action("rename_window", Self.window, detail: "logs"), "Agent renamed window 2:srv to logs"),
            (action("rename_window", Self.window), "Agent renamed window 2:srv"),
            (action("close_window", Self.window), "Agent closed window 2:srv"),
            (action("close_window", Self.session), "Agent closed a window"),
            (action("new_window", Self.session, detail: "3"), "Agent opened window 3"),
            (action("new_window", Self.session), "Agent opened a window"),
            (action("switch_session", Self.session), "Agent switched to session work"),
            (action("open_session", Self.session), "Agent opened session work"),
            (action("kill_session", Self.session), "Agent ended session work"),
            (action("list_servers", Self.session), "Agent used list_servers in session work")
        ]
        for (action, phrase) in cases {
            XCTAssertEqual(AgentActionPhrase.pastTense(action), phrase, action.tool)
        }
    }

    func testAFailedCallSaysWhatItCouldNotDo() {
        let cases: [(AgentAction, String)] = [
            (action("type_text", Self.pane, failed: true), "Agent couldn't type in window 2"),
            (action("send_keys", Self.pane, failed: true), "Agent couldn't send keys in window 2"),
            (action("zoom_pane", Self.pane, verb: "unzoomed", failed: true),
             "Agent couldn't unzoom pane %3 in window 2"),
            (action("kill_session", Self.session, failed: true), "Agent couldn't end session work"),
            (action("new_window", Self.session, failed: true), "Agent couldn't open a window")
        ]
        for (action, phrase) in cases {
            XCTAssertEqual(AgentActionPhrase.pastTense(action), phrase, action.tool)
        }
    }

    func testTitleAndProgressiveUseTheSameWords() {
        XCTAssertEqual(AgentActionPhrase.title(tool: "read_pane", action: action("read_pane", Self.pane)),
                       "Read pane %3 in window 2")
        XCTAssertEqual(AgentActionPhrase.progressive(tool: "send_keys", action: action("send_keys", Self.pane)),
                       "Sending keys in window 2")
        XCTAssertEqual(
            AgentActionPhrase.progressive(tool: "run_command", action: action("run_command", Self.pane, detail: "ls")),
            "Running ls in window 2"
        )
    }
}
