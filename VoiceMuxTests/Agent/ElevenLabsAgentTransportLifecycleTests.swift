import ElevenLabs
import XCTest
@testable import VoiceMux

/// A store whose `appSecret()` waits until the test calls `resume()`.
private actor SuspendingCredentialStore: AgentCredentialStore {
    private var waiter: CheckedContinuation<Void, Never>?

    func loadConfiguration() async throws -> AgentConfiguration? { nil }
    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {}

    func appSecret() async throws -> String? {
        await withCheckedContinuation { waiter = $0 }
        return "secret"
    }

    var isSuspended: Bool { waiter != nil }

    func resume() {
        waiter?.resume()
        waiter = nil
    }
}

private final class OfflineURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

@MainActor final class ElevenLabsAgentTransportLifecycleTests: XCTestCase {
    /// Every request fails locally (the stub has no handler), so nothing reaches the network.
    private static func offlineTokenProvider() -> AgentTokenProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineURLProtocol.self]
        return AgentTokenProvider(session: URLSession(configuration: config))
    }

    func testEndWhileReadingSecretStartsNoConversation() async throws {
        let store = SuspendingCredentialStore()
        var clientsMade = 0
        let transport = ElevenLabsAgentTransport(
            configuration: AgentConfiguration(
                agentID: "agent",
                tokenEndpoint: URL(string: "https://example.invalid/token"),
                voiceEnabled: true),
            credentials: store,
            tokenProvider: Self.offlineTokenProvider(),
            makeClient: { callbacks in
                clientsMade += 1
                return ConversationClient(callbacks: callbacks)
            })

        let start = Task { try await transport.start(mode: .text, dynamicVariables: [:]) }
        while !(await store.isSuspended) { await Task.yield() }
        await transport.end()
        await store.resume()

        do {
            try await start.value
            XCTFail("start should throw after end")
        } catch is CancellationError {
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(clientsMade, 0)
    }
}
