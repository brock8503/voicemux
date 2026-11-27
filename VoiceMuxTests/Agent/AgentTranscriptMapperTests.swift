import XCTest
@testable import VoiceMux

final class AgentTranscriptMapperTests: XCTestCase {
    func testUserAndAgentMessagesKeepOrder() {
        let entries = [
            AgentHistoryEntry(id: "u1", kind: .user("hi")),
            AgentHistoryEntry(id: "a1", kind: .agent("hello", isFinal: true)),
            AgentHistoryEntry(id: "u2", kind: .user("list panes")),
        ]
        let items = AgentTranscriptMapper.map(entries, toolStatuses: [:], toolSummaries: [:])
        XCTAssertEqual(items, [
            .user(id: "u1", text: "hi"),
            .agent(id: "a1", text: "hello", isFinal: true),
            .user(id: "u2", text: "list panes"),
        ])
    }

    func testToolEntryUsesStatusAndSummary() {
        let entries = [AgentHistoryEntry(id: "tool_call:c1", kind: .tool(callID: "c1", name: "read_pane"))]
        let items = AgentTranscriptMapper.map(
            entries,
            toolStatuses: ["c1": .done],
            toolSummaries: ["c1": #"pane: "%3""#])
        XCTAssertEqual(items, [
            .tool(AgentToolRecord(id: "c1", name: "read_pane", summary: #"pane: "%3""#, status: .done)),
        ])
    }

    func testToolWithoutStatusIsRunning() {
        let entries = [AgentHistoryEntry(id: "tool_call:c2", kind: .tool(callID: "c2", name: "webhook"))]
        let items = AgentTranscriptMapper.map(entries, toolStatuses: [:], toolSummaries: [:])
        XCTAssertEqual(items, [
            .tool(AgentToolRecord(id: "c2", name: "webhook", summary: "", status: .running)),
        ])
    }

    func testNonFinalAgentMessageMarkedNotFinal() {
        let entries = [AgentHistoryEntry(id: "a1", kind: .agent("Looking", isFinal: false))]
        let items = AgentTranscriptMapper.map(entries, toolStatuses: [:], toolSummaries: [:])
        XCTAssertEqual(items, [.agent(id: "a1", text: "Looking", isFinal: false)])
    }
}
