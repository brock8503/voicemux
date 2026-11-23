import ElevenLabs
import XCTest
@testable import Remux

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
}
