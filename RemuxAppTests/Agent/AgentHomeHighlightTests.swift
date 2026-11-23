import XCTest
@testable import Remux

final class AgentHomeHighlightTests: XCTestCase {
    private func open(_ id: String, _ summary: String, _ status: AgentToolStatus) -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: id, name: "open_session", summary: summary, status: status))
    }

    func testRunningOpenSessionHighlights() {
        let items = [open("1", "server: \"mac\", session: \"main\"", .running)]
        XCTAssertEqual(AgentHomeHighlight.make(items), AgentHomeHighlight(server: "mac", session: "main"))
    }

    func testLatestRunningWins() {
        let items = [
            open("1", "server: \"a\", session: \"x\"", .running),
            open("2", "server: \"b\", session: \"y\"", .running),
        ]
        XCTAssertEqual(AgentHomeHighlight.make(items), AgentHomeHighlight(server: "b", session: "y"))
    }

    func testDoneOpenSessionDoesNotHighlight() {
        XCTAssertNil(AgentHomeHighlight.make([open("1", "server: \"mac\", session: \"main\"", .done)]))
    }

    func testNoHighlightWhenOpenFails() {
        let summary = "server: \"mac\", session: \"main\""
        for status in [AgentToolStatus.failed("x"), .awaitingApproval, .denied] {
            XCTAssertNil(AgentHomeHighlight.make([open("1", summary, status)]))
        }
    }

    func testOtherToolsAndMalformedSummariesIgnored() {
        let other = AgentTranscriptItem.tool(AgentToolRecord(
            id: "o", name: "read_pane", summary: "server: \"mac\", session: \"main\"", status: .running))
        XCTAssertNil(AgentHomeHighlight.make([other, open("1", "garbage", .running), open("2", "", .running)]))
    }

    func testSummaryFormatMatchesRouter() throws {
        for (server, session) in [("mac", "main"), ("my \"box\", home", "dev, \"two\""), ("héllo", "a b")] {
            let args = try JSONSerialization.data(withJSONObject: ["server": server, "session": session])
            let summary = AgentToolSummary.format(name: "open_session", arguments: args)
            XCTAssertEqual(
                AgentHomeHighlight.make([open("1", summary, .running)]),
                AgentHomeHighlight(server: server, session: session), summary)
        }
    }

    func testMatchesServerDisplayNameAndSessionWithoutRegardToCase() {
        let highlight = AgentHomeHighlight(server: "mac-mini", session: "Logs")
        XCTAssertTrue(highlight.matches(server: "Mac-Mini", session: "logs"))
        XCTAssertFalse(highlight.matches(server: "mac-mini", session: "logs-2"))
        XCTAssertFalse(highlight.matches(server: "build-box", session: "logs"))
    }

    func testRunningRecordIsTheLatestRunningOpenSession() {
        let items = [
            open("1", "server: \"a\", session: \"x\"", .running),
            open("2", "server: \"b\", session: \"y\"", .running),
            open("3", "server: \"c\", session: \"z\"", .done),
        ]
        XCTAssertEqual(AgentHomeHighlight.runningRecord(in: items)?.id, "2")
        XCTAssertNil(AgentHomeHighlight.runningRecord(in: [open("1", "server: \"a\", session: \"x\"", .failed("no"))]))
    }
}
