import ElevenLabs
import XCTest
@testable import Remux

private actor NoCredentials: AgentCredentialStore {
    func loadConfiguration() async throws -> AgentConfiguration? { nil }
    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {}
    func appSecret() async throws -> String? { nil }
}

/// `.connected` is not covered: the SDK's `CallInfo` has no public initializer.
@MainActor final class ElevenLabsAgentTransportMappingTests: XCTestCase {
    func testIdleMapsToIdle() {
        XCTAssertEqual(ElevenLabsAgentTransport.phase(from: .idle), .idle)
    }

    func testConnectingMapsToConnecting() {
        XCTAssertEqual(ElevenLabsAgentTransport.phase(from: .connecting(.resolvingToken)), .connecting)
        XCTAssertEqual(ElevenLabsAgentTransport.phase(from: .connecting(.waitingForAgent(timeout: 3))), .connecting)
    }

    func testUserEndedHasNoReason() {
        XCTAssertEqual(ElevenLabsAgentTransport.phase(from: .ended(reason: .userEnded)), .ended(reason: nil))
    }

    func testAgentEndedHasReadableReason() {
        let phase = ElevenLabsAgentTransport.phase(from: .ended(reason: .agentEnded(.init(message: "room closed"))))
        XCTAssertEqual(phase, .ended(reason: "The agent ended the conversation."))
    }

    func testErrorEndHasReadableReason() {
        let phase = ElevenLabsAgentTransport.phase(from: .ended(reason: .error(.init(message: "socket 1006"))))
        XCTAssertEqual(phase, .ended(reason: "The conversation ended because of a connection error."))
    }

    func testErrorMapsToFailedWithDescription() {
        let error = ConversationError.authenticationFailed("bad token")
        XCTAssertEqual(
            ElevenLabsAgentTransport.phase(from: .error(error)),
            .failed(message: error.localizedDescription))
    }

    func testAgentStatesMapToActivities() {
        XCTAssertEqual(ElevenLabsAgentTransport.activity(from: .listening), .listening)
        XCTAssertEqual(ElevenLabsAgentTransport.activity(from: .thinking), .thinking)
        XCTAssertEqual(ElevenLabsAgentTransport.activity(from: .speaking), .speaking)
    }

    func testResultReplyMapsToResult() throws {
        XCTAssertEqual(try ElevenLabsAgentTransport.clientReply(for: .result("ok")), .result("ok"))
        XCTAssertEqual(try ElevenLabsAgentTransport.clientReply(for: .pending), .pending)
    }

    func testRejectedReplyThrowsUserRejected() {
        XCTAssertThrowsError(try ElevenLabsAgentTransport.clientReply(for: .failure(message: "no", userRejected: true))) {
            XCTAssertEqual($0 as? ClientToolError, ClientToolError("no", errorType: .userRejected))
        }
        XCTAssertThrowsError(try ElevenLabsAgentTransport.clientReply(for: .failure(message: "boom", userRejected: false))) {
            XCTAssertEqual($0 as? ClientToolError, ClientToolError("boom"))
        }
    }

    func testPendingResolutionEvents() throws {
        XCTAssertNil(ElevenLabsAgentTransport.toolResultEvent(callID: "c1", reply: .pending))
        let result = try XCTUnwrap(ElevenLabsAgentTransport.toolResultEvent(callID: "c1", reply: .result("ok")))
        XCTAssertEqual(result.toolCallId, "c1")
        XCTAssertEqual(result.result, "ok")
        XCTAssertFalse(result.isError)
        let denied = try XCTUnwrap(ElevenLabsAgentTransport.toolResultEvent(
            callID: "c2", reply: .failure(message: "no", userRejected: true)))
        XCTAssertTrue(denied.isError)
        XCTAssertEqual(denied.errorType, .userRejected)
        let failed = try XCTUnwrap(ElevenLabsAgentTransport.toolResultEvent(
            callID: "c3", reply: .failure(message: "boom", userRejected: false)))
        XCTAssertTrue(failed.isError)
        XCTAssertNil(failed.errorType)
        XCTAssertEqual(failed.result, "boom")
    }

    // MARK: MCP calls

    /// An MCP call awaiting approval is announced once, with its arguments and server; every later record of it
    /// goes by its record id, apart from any client call t9.
    func testMCPCallsMapUnderTheirRecordID() async throws {
        let transport = ElevenLabsAgentTransport(
            configuration: AgentConfiguration(agentID: "agent", tokenEndpoint: nil, voiceEnabled: false),
            credentials: NoCredentials(),
            tokenProvider: AgentTokenProvider(session: URLSession(configuration: .ephemeral)))
        var iterator = transport.events.makeAsyncIterator()
        let args = Data(#"{"command":"ls"}"#.utf8)
        func call(_ state: MCPToolCallEvent.State) -> ElevenLabsAgentTransport.MCPCall {
            .init(id: "t9", name: "host_run", arguments: args, server: "remux-host", state: state)
        }
        transport.apply([call(.awaitingApproval)])
        transport.apply([call(.awaitingApproval)])
        transport.apply([call(.success)])

        guard case .mcpApprovalRequested(let approval)? = await iterator.next() else { return XCTFail("no approval") }
        XCTAssertEqual(approval, AgentMCPApproval(
            call: AgentToolCall(id: "t9", name: "host_run", arguments: args, expectsResponse: true), server: "remux-host"))
        guard case .transcript(let items)? = await iterator.next() else { return XCTFail("no transcript") }
        XCTAssertEqual(items, [.tool(AgentToolRecord(id: "mcp:t9", name: "host_run", summary: #"command: "ls""#, status: .done))])
    }
}
