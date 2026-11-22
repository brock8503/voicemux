import XCTest
@testable import Remux

@MainActor final class AgentSessionTests: XCTestCase {
    func testLaunchGoesLiveAndDocks() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        XCTAssertEqual(session.phase, .live)
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testDoubleLaunchStartsOnce() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        async let a: Void = session.launch(mode: .text)
        async let b: Void = session.launch(mode: .text)
        _ = await (a, b)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testSendAppendsUserAndAgentItems() async {
        let (session, _) = makeSession(script: .echo)
        await session.launch(mode: .text)
        await session.send("hello")
        XCTAssertEqual(session.transcript.map(\.plainText), ["hello", "echo: hello"])
    }

    func testToolCallReachesHandlerAndRecordsResult() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .result(#"{"servers":[]}"#) }
        await session.launch(mode: .text)
        await session.send("what servers")
        XCTAssertEqual(transport.toolReplies["t1"], .result(#"{"servers":[]}"#))
        XCTAssertEqual(session.toolRecord("t1")?.status, .done)
        XCTAssertEqual(session.toolRecord("t1")?.summary, #"server: "mac-mini", session: "logs""#)
    }

    func testImmediateReplyIsReturnedNotSent() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .result("ok") }
        await session.launch(mode: .text)
        await session.send("go")
        XCTAssertEqual(transport.sentToolResults, [])
        XCTAssertEqual(transport.toolReplies["t1"], .result("ok"))
    }

    func testPendingThenResolveSendsOnce() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await session.launch(mode: .text)
        await session.send("go")
        await session.resolvePendingTool(callID: "t1", reply: .result("closed"))
        XCTAssertEqual(session.toolRecord("t1")?.status, .done)
        XCTAssertEqual(transport.sentToolResults, ["t1"])
    }

    func testDoubleResolveSendsOnce() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await session.launch(mode: .text)
        await session.send("go")
        async let a: Void = session.resolvePendingTool(callID: "t1", reply: .result("x"))
        async let b: Void = session.resolvePendingTool(callID: "t1", reply: .result("x"))
        _ = await (a, b)
        XCTAssertEqual(transport.sentToolResults, ["t1"])
    }

    func testResolveSendFailureMarksFailed() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await session.launch(mode: .text)
        await session.send("go")
        transport.failSendToolResult = true
        await session.resolvePendingTool(callID: "t1", reply: .result("x"))
        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("Couldn't send the result to the agent."))
    }

    func testToggleMicFailureKeepsState() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .voice)
        transport.failSetMicMuted = true
        await session.toggleMic()
        XCTAssertFalse(session.isMicMuted)
        transport.failSetMicMuted = false
        await session.toggleMic()
        XCTAssertTrue(session.isMicMuted)
    }

    func testRelaunchWhileLiveRedocksHiddenPresentation() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        session.presentation = .hidden
        await session.launch(mode: .text)
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(transport.startCount, 1)
    }

    func testStaleTransportToolCallIgnored() async {
        let old = ScriptedAgentTransport(script: .liveOnStart)
        let new = ScriptedAgentTransport(script: .liveOnStart)
        var transports = [old, new]
        let session = AgentSession(transportFactory: { transports.removeFirst() }, contextProvider: { [:] })
        var handled = 0
        session.toolHandler = { _ in handled += 1; return .result("x") }
        await session.launch(mode: .text)
        let staleHandler = old.toolHandler
        await session.end()
        await session.launch(mode: .text)
        let reply = await staleHandler?(AgentToolCall(id: "s", name: "n", arguments: Data("{}".utf8), expectsResponse: true))
        XCTAssertEqual(handled, 0)
        XCTAssertNil(session.toolRecord("s"))
        XCTAssertEqual(reply, .failure(message: "The conversation has ended.", userRejected: false))
    }

    func testFailedToolReplyMarksRecordFailed() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "list_servers"))
        session.toolHandler = { _ in .failure(message: "No such server", userRejected: false) }
        await session.launch(mode: .text)
        await session.send("go")
        XCTAssertEqual(session.toolRecord("t1")?.status, .failed("No such server"))
        XCTAssertEqual(transport.toolReplies["t1"], .failure(message: "No such server", userRejected: false))
    }

    func testPendingToolStaysAwaitingUntilResolved() async {
        let (session, transport) = makeSession(script: .toolOnText(name: "close_window"))
        session.toolHandler = { _ in .pending }
        await session.launch(mode: .text)
        await session.send("close it")
        XCTAssertEqual(session.toolRecord("t1")?.status, .awaitingApproval)
        XCTAssertNil(transport.toolReplies["t1"])
        await session.resolvePendingTool(callID: "t1", reply: .failure(message: "Denied", userRejected: true))
        XCTAssertEqual(session.toolRecord("t1")?.status, .denied)
        XCTAssertEqual(transport.toolReplies["t1"], .failure(message: "Denied", userRejected: true))
    }

    func testTransportFailureThenRelaunchStartsNewConversation() async {
        let (session, transport) = makeSession(script: .failOnText)
        await session.launch(mode: .text)
        await session.send("boom")
        XCTAssertEqual(session.phase, .failed(message: "Connection lost"))
        await session.launch(mode: .text)
        XCTAssertEqual(transport.startCount, 2)
        XCTAssertEqual(session.phase, .live)
    }

    func testLaunchWithoutConfigurationRequestsSetup() async {
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent },
            contextProvider: { [:] })
        await session.launch(mode: .text)
        XCTAssertEqual(session.phase, .failed(message: "Set up the agent in Settings first."))
    }

    func testEndStopsTransport() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        await session.end()
        XCTAssertEqual(session.phase, .ended(reason: nil))
        XCTAssertEqual(transport.endCount, 1)
    }

    func testPushContextReachesTransport() async {
        let (session, transport) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        await session.pushContext("on pane %3")
        XCTAssertEqual(transport.contextUpdates, ["on pane %3"])
    }
}

final class AgentToolSummaryTests: XCTestCase {
    func testFormatsSortedKeysWithQuotedStrings() {
        let data = Data(#"{"session":"logs","server":"mac-mini"}"#.utf8)
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: data), #"server: "mac-mini", session: "logs""#)
    }

    func testFormatsArraysAndNumbers() {
        let data = Data(#"{"panes":["%1","%2"],"lines":40,"all":true}"#.utf8)
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: data), "all: true, lines: 40, panes: [%1, %2]")
    }

    func testInvalidJSONFallsBackToRawText() {
        XCTAssertEqual(AgentToolSummary.format(name: "x", arguments: Data("not json".utf8)), "not json")
    }
}
