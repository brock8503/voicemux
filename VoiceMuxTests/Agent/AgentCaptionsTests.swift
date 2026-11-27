import XCTest
@testable import VoiceMux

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

    // MARK: Targets

    private func action(_ id: String, _ target: AgentActionTarget) -> AgentAction {
        AgentAction(id: id, tool: "read_pane", verb: "reading", target: target, startedAt: .now)
    }

    private func target(
        window: String? = nil, index: Int? = nil, name: String? = nil, pane: String? = nil, session: String = "init"
    ) -> AgentActionTarget {
        AgentActionTarget(
            server: "mac-mini", session: session, window: window, pane: pane, paneCommand: nil, panePath: nil,
            windowIndex: index, windowName: name)
    }

    func testTickerIncludesTarget() {
        let c = AgentCaptions.make(
            [tool("t1"), tool("t2")],
            actions: [action("t1", target(window: "@2", index: 2, name: "server", pane: "%3"))]
        )
        XCTAssertEqual(c.ticker.map(\.target), ["2:server", nil], "a call the terminal shows nothing for has no target")
        XCTAssertEqual(c.ticker.map(\.record.id), ["t1", "t2"])
    }

    /// The window goes by its index and name as the tabs show them; without a window, the pane, then the session.
    func testTickerTargetFallsBackFromWindowToPaneToSession() {
        XCTAssertEqual(AgentActionPhrase.target(target(window: "@2", index: 2, name: "server", pane: "%3")), "2:server")
        XCTAssertEqual(AgentActionPhrase.target(target(window: "@2", index: 2, name: "")), "2")
        XCTAssertEqual(AgentActionPhrase.target(target(window: "@2", name: "server")), "server")
        XCTAssertEqual(AgentActionPhrase.target(target(window: "@2")), "init", "a window the screen didn't list is never shown by its tmux id")
        XCTAssertEqual(AgentActionPhrase.target(target(window: "@2", pane: "%3")), "%3")
        XCTAssertEqual(AgentActionPhrase.target(target(pane: "%9")), "%9")
        XCTAssertEqual(AgentActionPhrase.target(target(session: "work")), "work")
    }

    /// The router fills in the index and name the screen shows for the window it resolves.
    @MainActor func testResolvedTargetsCarryTheWindowAsShown() throws {
        let screen = AgentScreenState.terminal(AgentTerminalState(
            server: "mac-mini", session: "init", backend: .tmux,
            windows: [AgentWindowSummary(id: "@2", index: 2, name: "server", active: true)],
            focusedWindow: "@2", focusedPane: "%3",
            panes: [AgentPaneSummary(id: "%3", window: "@2", command: "zsh", path: "/tmp", active: true)]
        ))
        let resolved = try XCTUnwrap(
            AgentActionTarget.resolve(tool: "read_pane", arguments: try AgentToolArguments(Data("{}".utf8)), on: screen))
        XCTAssertEqual(AgentActionPhrase.target(resolved), "2:server")
    }

    func testTickerUsesTheNewestRunOfAReusedCallID() {
        let c = AgentCaptions.make(
            [tool("t1")],
            actions: [action("t1", target(pane: "%1")), action("t1", target(pane: "%2"))]
        )
        XCTAssertEqual(c.ticker.first?.target, "%2")
    }
}
