import ElevenLabs
import XCTest
@testable import VoiceMux

private actor NoCredentials: AgentCredentialStore {
    func loadConfiguration() async throws -> AgentConfiguration? { nil }
    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {}
    func appSecret() async throws -> String? { nil }
}

/// Pins the behaviour the transport relies on in the ElevenLabs SDK, through the SDK's public types.
/// The SDK's `ConversationClient` has no protocol and its session is internal, so the MCP approval
/// answer cannot be observed on a live client; only its not-connected path is covered here.
@MainActor final class ElevenLabsAgentTransportContractTests: XCTestCase {
    private func makeTransport() -> ElevenLabsAgentTransport {
        ElevenLabsAgentTransport(
            configuration: AgentConfiguration(agentID: "agent", tokenEndpoint: nil, voiceEnabled: false),
            credentials: NoCredentials(),
            tokenProvider: AgentTokenProvider(session: URLSession(configuration: .ephemeral)))
    }

    private func event(
        name: String = "list_servers", id: String = "c1", arguments: String = "{}", expectsResponse: Bool = true
    ) -> ClientToolCallEvent {
        ClientToolCallEvent(
            toolName: name, toolCallId: id, parametersData: Data(arguments.utf8), eventId: 1,
            expectsResponse: expectsResponse)
    }

    func testSDKVersionIsPinned() {
        XCTAssertEqual(ElevenLabs.version, "4.0.0")
    }

    func testResultReplyMapsToSDKResult() async throws {
        let transport = makeTransport()
        transport.toolHandler = { _ in .result(#"{"ok":true}"#) }
        let reply = try await transport.makeClientToolHandler()(event())
        XCTAssertEqual(reply, .result(#"{"ok":true}"#))
    }

    func testPendingMapsToSDKPending() async throws {
        let transport = makeTransport()
        transport.toolHandler = { _ in .pending }
        let reply = try await transport.makeClientToolHandler()(event())
        XCTAssertEqual(reply, .pending)
    }

    func testUserRejectedThrowsClientToolErrorWithUserRejectedType() async throws {
        let transport = makeTransport()
        transport.toolHandler = { _ in .failure(message: "declined", userRejected: true) }
        do {
            _ = try await transport.makeClientToolHandler()(event())
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? ClientToolError, ClientToolError("declined", errorType: .userRejected))
        }
    }

    func testFailureThrowsPlainClientToolError() async throws {
        let transport = makeTransport()
        transport.toolHandler = { _ in .failure(message: "boom", userRejected: false) }
        do {
            _ = try await transport.makeClientToolHandler()(event())
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? ClientToolError, ClientToolError("boom"))
        }
    }

    func testMissingToolHandlerFails() async throws {
        let transport = makeTransport()
        do {
            _ = try await transport.makeClientToolHandler()(event())
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? ClientToolError, ClientToolError("Tools are unavailable."))
        }
    }

    func testHandlerReceivesArgumentsVerbatim() async throws {
        let transport = makeTransport()
        var received: AgentToolCall?
        transport.toolHandler = { call in
            received = call
            return .result("ok")
        }
        let arguments = #"{"server":"a","nested":{"n":[1,2]}}"#
        _ = try await transport.makeClientToolHandler()(
            event(name: "host_run", id: "c9", arguments: arguments, expectsResponse: false))
        XCTAssertEqual(
            received,
            AgentToolCall(id: "c9", name: "host_run", arguments: Data(arguments.utf8), expectsResponse: false))
    }

    func testHandlerAfterTransportReleasedThrows() async throws {
        var transport: ElevenLabsAgentTransport? = makeTransport()
        let handler = try XCTUnwrap(transport?.makeClientToolHandler())
        transport = nil
        do {
            _ = try await handler(event())
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? ClientToolError, ClientToolError("The conversation has ended."))
        }
    }

    // MARK: MCP

    func testMCPCallAwaitingApprovalMapsToApprovalRequest() async throws {
        let transport = makeTransport()
        var iterator = transport.events.makeAsyncIterator()
        let arguments = Data(#"{"command":"ls -la"}"#.utf8)
        transport.apply([.init(id: "m1", name: "host_run", arguments: arguments, state: .awaitingApproval)])
        guard case .mcpApprovalRequested(let approval)? = await iterator.next() else { return XCTFail("no approval") }
        XCTAssertEqual(approval.call.id, "m1")
        XCTAssertEqual(approval.call.name, "host_run")
        XCTAssertEqual(approval.call.arguments, arguments)
    }

    func testAnsweringApprovalWithoutConversationThrowsNotConnected() async throws {
        let transport = makeTransport()
        do {
            try await transport.answerMCPApproval(callID: "m1", approved: true)
            XCTFail("expected a throw")
        } catch {
            XCTAssertEqual(error as? ConversationError, .notConnected)
        }
    }

    // MARK: MCP approval answers

    private func announceMCPCall(_ transport: ElevenLabsAgentTransport, id: String = "m1") async {
        var iterator = transport.events.makeAsyncIterator()
        transport.apply([.init(id: id, name: "host_run", arguments: Data("{}".utf8), state: .awaitingApproval)])
        _ = await iterator.next()
    }

    private func answerStatus(approved: Bool) async throws -> (sent: [String], status: AgentToolStatus?) {
        let transport = makeTransport()
        var sent: [String] = []
        transport.mcpApprovalSender = { id, value in sent.append("\(id):\(value)") }
        var iterator = transport.events.makeAsyncIterator()
        transport.apply([.init(id: "m1", name: "host_run", arguments: Data("{}".utf8), state: .awaitingApproval)])
        _ = await iterator.next()
        try await transport.answerMCPApproval(callID: "m1", approved: approved)
        guard case .transcript(let items)? = await iterator.next(), case .tool(let record)? = items.first else {
            return (sent, nil)
        }
        XCTAssertEqual(record.id, AgentMCP.recordID("m1"))
        return (sent, record.status)
    }

    func testApprovalForwardsCallIDAndTrueThenRunning() async throws {
        let result = try await answerStatus(approved: true)
        XCTAssertEqual(result.sent, ["m1:true"])
        XCTAssertEqual(result.status, .running)
    }

    func testDenialForwardsCallIDAndFalseThenDenied() async throws {
        let result = try await answerStatus(approved: false)
        XCTAssertEqual(result.sent, ["m1:false"])
        XCTAssertEqual(result.status, .denied)
    }

    func testThrowingSenderLeavesStatusUntouched() async throws {
        struct Boom: Error {}
        let transport = makeTransport()
        transport.mcpApprovalSender = { _, _ in throw Boom() }
        await announceMCPCall(transport)
        var iterator = transport.events.makeAsyncIterator()
        do {
            try await transport.answerMCPApproval(callID: "m1", approved: true)
            XCTFail("expected a throw")
        } catch is Boom {}
        // No status transcript was emitted: the next event is the one yielded afterwards.
        transport.apply([.init(id: "m1", name: "host_run", arguments: Data("{}".utf8), state: .success)])
        guard case .transcript(let items)? = await iterator.next(), case .tool(let record)? = items.first else {
            return XCTFail("no transcript")
        }
        XCTAssertEqual(record.status, .done)
    }
}
