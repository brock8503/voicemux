import XCTest
@testable import Remux

final class AgentCaptionsTests: XCTestCase {
    private func tool(_ id: String) -> AgentTranscriptItem {
        .tool(AgentToolRecord(id: id, name: id, summary: "", status: .done))
    }

    func testAgentLineIsLatestAgentMessage() {
        let c = AgentCaptions.make([
            .agent(id: "a1", text: "first", isFinal: true),
            .user(id: "u1", text: "hi"),
            .agent(id: "a2", text: "  second \n", isFinal: true),
        ])
        XCTAssertEqual(c.agentLine, "second")
    }

    /// The voice screen speaks for the voice conversation, not the text one it carried on.
    func testCaptionsStopAtTheDivider() {
        let c = AgentCaptions.make([
            .user(id: "u1", text: "typed"),
            .agent(id: "a1", text: "text answer", isFinal: true),
            tool("t1"),
            .divider(id: "d", text: "Switched to voice"),
        ])
        XCTAssertNil(c.agentLine)
        XCTAssertNil(c.heardLine)
        XCTAssertEqual(c.ticker, [])
    }

    func testAgentLineNilWhenNoneOrEmpty() {
        XCTAssertNil(AgentCaptions.make([]).agentLine)
        XCTAssertNil(AgentCaptions.make([.agent(id: "a", text: "  \n", isFinal: false)]).agentLine)
    }

    func testHeardLineIsLatestUserMessageAfterIt() {
        let c = AgentCaptions.make([
            .agent(id: "a1", text: "hello", isFinal: true),
            .user(id: "u1", text: "old"),
            .user(id: "u2", text: " list panes "),
        ])
        XCTAssertEqual(c.heardLine, "list panes")
        XCTAssertEqual(AgentCaptions.make([.user(id: "u", text: "hey")]).heardLine, "hey")
    }

    func testHeardLineNilWhenAgentSpokeLast() {
        let c = AgentCaptions.make([
            .user(id: "u1", text: "hi"),
            .agent(id: "a1", text: "hello", isFinal: true),
        ])
        XCTAssertNil(c.heardLine)
    }

    func testTickerKeepsLastThreeTools() {
        let c = AgentCaptions.make([tool("t1"), tool("t2"), .agent(id: "a", text: "x", isFinal: true), tool("t3"), tool("t4")])
        XCTAssertEqual(c.ticker.map(\.id), ["t2", "t3", "t4"])
        XCTAssertEqual(AgentCaptions.make([tool("t1")]).ticker.map(\.id), ["t1"])
    }

    func testNonFinalAgentTextShownWhileStreaming() {
        let c = AgentCaptions.make([.agent(id: "a", text: "partial resp", isFinal: false)])
        XCTAssertEqual(c.agentLine, "partial resp")
    }

    func testAgentLineKeepsThePreviousLineWhileTheNextOneIsAnEmptyPlaceholder() {
        let c = AgentCaptions.make([
            .agent(id: "a1", text: "The server is back up.", isFinal: true),
            .user(id: "u1", text: "is it healthy now?"),
            .agent(id: "a2", text: "", isFinal: false),
        ])
        XCTAssertEqual(c.agentLine, "The server is back up.")
        XCTAssertEqual(c.heardLine, "is it healthy now?", "an empty placeholder hasn't answered the user yet")
    }

    func testHeardLineSkipsWhitespaceOnlyUserMessages() {
        let c = AgentCaptions.make([
            .agent(id: "a1", text: "hello", isFinal: true),
            .user(id: "u1", text: "list panes"),
            .user(id: "u2", text: "  \n "),
        ])
        XCTAssertEqual(c.heardLine, "list panes")
        XCTAssertNil(AgentCaptions.make([
            .user(id: "u1", text: "hi"),
            .agent(id: "a1", text: "hello", isFinal: true),
            .user(id: "u2", text: " "),
        ]).heardLine, "a blank message after the answer brings back nothing the agent already answered")
    }
}
