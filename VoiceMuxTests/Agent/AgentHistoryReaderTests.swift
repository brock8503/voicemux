import XCTest
@testable import VoiceMux

/// The user's line as it is spoken: the SDK's tentative transcripts, each under a new id, then the final one.
final class AgentHistoryReaderTests: XCTestCase {
    private func user(_ id: String, _ text: String, final: Bool, event: Int? = 7) -> AgentHistoryItem {
        .user(AgentHistoryMessage(id: id, text: text, isFinal: final, eventID: event))
    }

    private func agent(_ id: String, _ text: String, final: Bool = true) -> AgentHistoryItem {
        .agent(AgentHistoryMessage(id: id, text: text, isFinal: final, eventID: 3))
    }

    func testATentativeLineKeepsOneIDAsItGrows() {
        var reader = AgentHistoryReader()
        let first = reader.entries(from: [user("u-a", "restart", final: false)])
        let second = reader.entries(from: [user("u-b", "restart the server", final: false)])
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(second, [AgentHistoryEntry(id: first[0].id, kind: .user("restart the server"))])
    }

    /// The SDK updates the tentative message in place when the final one has its event id.
    func testTheFinalLineTakesTheTentativeLinesID() {
        var reader = AgentHistoryReader()
        let live = reader.entries(from: [user("u-a", "restart the", final: false)])[0].id
        let settled = reader.entries(from: [user("u-a", "restart the server and check it", final: true)])
        XCTAssertEqual(settled, [AgentHistoryEntry(id: live, kind: .user("restart the server and check it"))])
    }

    /// The SDK drops the tentative message and appends a new one when the event ids differ.
    func testAFinalLineUnderANewIDStillReplacesTheTentativeLine() {
        var reader = AgentHistoryReader()
        let live = reader.entries(from: [user("u-a", "restart the", final: false, event: 7)])[0].id
        let settled = reader.entries(from: [user("u-final", "restart the server", final: true, event: 8)])
        XCTAssertEqual(settled.map(\.id), [live])
        let again = reader.entries(from: [user("u-final", "restart the server", final: true, event: 8)])
        XCTAssertEqual(again.map(\.id), [live])
    }

    func testTheNextSpokenLineGetsItsOwnID() {
        var reader = AgentHistoryReader()
        let firstLive = reader.entries(from: [user("u-a", "one", final: false)])[0].id
        _ = reader.entries(from: [user("u-1", "one", final: true)])
        let entries = reader.entries(from: [
            user("u-1", "one", final: true), agent("r1", "Done."), user("u-b", "two", final: false, event: 9)
        ])
        XCTAssertEqual(entries.map(\.id), [firstLive, "r1", entries[2].id])
        XCTAssertNotEqual(entries[2].id, firstLive)
        XCTAssertEqual(entries[2].kind, .user("two"))
    }

    /// A message typed in the app is already in the session's transcript as a local item.
    func testATypedMessageIsLeftOut() {
        var reader = AgentHistoryReader()
        let entries = reader.entries(from: [user("u-t", "typed", final: true, event: nil), agent("r1", "Hi")])
        XCTAssertEqual(entries.map(\.id), ["r1"])
    }

    /// A final line that no tentative one came before keeps the history's id, as before.
    func testAFinalLineWithoutATentativeOneKeepsItsID() {
        var reader = AgentHistoryReader()
        let entries = reader.entries(from: [user("u-1", "hello", final: true)])
        XCTAssertEqual(entries, [AgentHistoryEntry(id: "u-1", kind: .user("hello"))])
    }

    func testAgentAndToolItemsKeepTheirIDs() {
        var reader = AgentHistoryReader()
        let entries = reader.entries(from: [
            agent("r1", "Looking", final: false), .tool(id: "tool_call:c1", callID: "c1", name: "read_pane")
        ])
        XCTAssertEqual(entries, [
            AgentHistoryEntry(id: "r1", kind: .agent("Looking", isFinal: false)),
            AgentHistoryEntry(id: "tool_call:c1", kind: .tool(callID: "c1", name: "read_pane"))
        ])
    }
}
