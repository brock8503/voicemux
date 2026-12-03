@testable import VoiceMux
import XCTest

/// The bar folds into the small toolbar only once the agent has been quiet: nothing new said and nothing running.
final class AgentDockFoldTests: XCTestCase {
    private func tool(_ status: AgentToolStatus) -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: "t1", name: "read_pane", summary: "pane: %4", status: status))
    }

    private let said = AgentTranscriptItem.agent(id: "a1", text: "Your shell is at a prompt.", isFinal: true)
    private let offscreen = AgentOffscreenActivity(
        action: AgentAction(
            id: "a1", tool: "read_pane", verb: "reading",
            target: AgentActionTarget(server: "mac", session: "logs", window: nil, pane: "%4", paneCommand: nil, panePath: nil),
            startedAt: ContinuousClock.now
        ),
        shown: AgentTerminalState(
            server: "mac", session: "work", backend: .tmux, windows: [], focusedWindow: nil, focusedPane: nil, panes: []
        )
    )

    func testFoldsWhenNothingIsRunning() {
        let key = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: [said, tool(.done)], offscreen: nil)
        XCTAssertTrue(key.mayFold)
    }

    /// A slow call keeps the bar open however long it runs, with the agent's last line unchanged.
    func testStaysOpenWhileACallRuns() {
        let key = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: [said, tool(.running)], offscreen: nil)
        XCTAssertFalse(key.mayFold)
    }

    /// Folded, a request waiting for the user would hide behind the toolbar's composer.
    func testStaysOpenWhileACallAwaitsApproval() {
        let key = AgentDockView.FoldKey(line: "Tap to review", transcript: [said, tool(.awaitingApproval)], offscreen: nil)
        XCTAssertFalse(key.mayFold)
    }

    /// The chip naming what the agent does out of sight is in the bar.
    func testStaysOpenWhileTheChipNamesWorkOffScreen() {
        let key = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: [said, tool(.done)], offscreen: offscreen)
        XCTAssertFalse(key.mayFold)
    }

    /// A call carried over from a text conversation keeps the status it had when the voice one began, and is
    /// never answered: it doesn't keep the bar open.
    func testACallCarriedOverFromTheTextConversationIsntWork() {
        let carried = AgentTranscriptItem.tool(
            AgentToolRecord(id: "earlier-1-t1", name: "read_pane", summary: "pane: %4", status: .running)
        )
        let transcript = [carried, .divider(id: "divider-1", text: "Switched to voice"), said]
        let key = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: transcript, offscreen: nil)
        XCTAssertTrue(key.mayFold)
    }

    /// The quiet time is counted from when the work stops, not from the agent's last line.
    func testTheQuietTimeStartsAgainWhenACallEnds() {
        let running = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: [said, tool(.running)], offscreen: nil)
        let done = AgentDockView.FoldKey(line: "Your shell is at a prompt.", transcript: [said, tool(.done)], offscreen: nil)
        XCTAssertNotEqual(running, done)
    }
}
