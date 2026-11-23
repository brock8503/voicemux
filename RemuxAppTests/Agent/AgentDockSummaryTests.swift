import XCTest
@testable import Remux

final class AgentDockSummaryTests: XCTestCase {
    private func tool(_ name: String, _ status: AgentToolStatus, summary: String = "") -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: "t-\(name)", name: name, summary: summary, status: status))
    }

    private func agent(_ text: String, id: String = "a") -> AgentTranscriptItem {
        .agent(id: id, text: text, isFinal: true)
    }

    private func make(
        _ phase: AgentPhase = .live,
        _ activity: AgentActivity = .listening,
        _ transcript: [AgentTranscriptItem] = []
    ) -> AgentDockSummary {
        AgentDockSummary.make(phase: phase, activity: activity, transcript: transcript)
    }

    func testConnecting() {
        XCTAssertEqual(make(.connecting), AgentDockSummary(caption: nil, line: "Connecting…"))
    }

    func testFailedShowsMessage() {
        XCTAssertEqual(make(.failed(message: "No network"), .listening, [agent("hi")]).line, "No network")
    }

    func testEndedShowsReasonOrDefault() {
        XCTAssertEqual(make(.ended(reason: "Timed out")).line, "Timed out")
        XCTAssertEqual(make(.ended(reason: nil)).line, "Conversation ended")
    }

    func testRunningToolCaptionWithLastAgentText() {
        let s = make(.live, .thinking, [agent("Checking the pane"), tool("read_pane", .running)])
        XCTAssertEqual(s.caption, "read_pane · running")
        XCTAssertEqual(s.line, "Checking the pane")
    }

    func testRunningToolWithoutAgentTextSaysWorking() {
        let s = make(.live, .thinking, [tool("read_pane", .running)])
        XCTAssertEqual(s.caption, "read_pane · running")
        XCTAssertEqual(s.line, "Working…")
    }

    func testToolAwaitingApproval() {
        let s = make(.live, .thinking, [agent("Sending"), tool("send_keys", .awaitingApproval)])
        XCTAssertEqual(s.caption, "send_keys · needs approval")
        XCTAssertEqual(s.line, "Tap to review")
    }

    func testDoneToolWithinLastThreeItemsShowsSummary() {
        let s = make(.live, .listening, [tool("read_pane", .done, summary: "pane: \"%3\""), agent("Done"), agent("Anything else?", id: "b")])
        XCTAssertEqual(s.caption, "read_pane · pane: \"%3\"")
        XCTAssertEqual(s.line, "Anything else?")
    }

    func testDoneToolOlderThanThreeItemsHasNoCaption() {
        let s = make(.live, .listening, [
            tool("read_pane", .done, summary: "x"), agent("a1", id: "1"), agent("a2", id: "2"), agent("a3", id: "3"),
        ])
        XCTAssertNil(s.caption)
        XCTAssertEqual(s.line, "a3")
    }

    func testLongToolSummaryIsTruncated() {
        let long = String(repeating: "x", count: 80)
        let s = make(.live, .listening, [tool("t", .done, summary: long)])
        XCTAssertEqual(s.caption, "t · " + String(repeating: "x", count: 59) + "…")
    }

    func testActivityFallbacks() {
        XCTAssertEqual(make(.live, .listening), AgentDockSummary(caption: nil, line: "Listening"))
        XCTAssertEqual(make(.live, .thinking).line, "Thinking…")
        XCTAssertEqual(make(.live, .speaking).line, "Speaking")
    }

    func testLastAgentTextWins() {
        XCTAssertEqual(make(.live, .speaking, [agent("one", id: "1"), .user(id: "u", text: "q"), agent("two", id: "2")]).line, "two")
    }

    func testLongTextCollapsesToFirstLine() {
        let s = make(.live, .speaking, [agent("  First line  \nsecond\nthird")])
        XCTAssertEqual(s.line, "First line")
    }

    func testEmptyFirstLineFallsThrough() {
        XCTAssertEqual(make(.live, .thinking, [agent("\nbody")]).line, "Thinking…")
    }
}
