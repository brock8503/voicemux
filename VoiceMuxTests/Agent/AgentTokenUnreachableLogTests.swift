import XCTest
@testable import VoiceMux

/// A token request that gets no answer logs why, without the endpoint: no network, a timeout and a captive portal's
/// broken TLS all show the user one "couldn't reach" line, so the log is where they differ.
final class AgentTokenUnreachableLogTests: XCTestCase {
    private let endpoint = URL(string: "https://example.test/agent/token")!

    override func setUp() {
        super.setUp()
        VoiceMuxLogger.shared.store.clear()
    }

    override func tearDown() {
        AgentTokenStubProtocol.handler = nil
        super.tearDown()
    }

    private func logLines() -> [String] {
        let store = VoiceMuxLogger.shared.store
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
    }

    func testAnUnreachableEndpointLogsTheURLErrorCodeButNotTheEndpoint() async {
        AgentTokenStubProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgentTokenStubProtocol.self]
        let provider = AgentTokenProvider(session: URLSession(configuration: config))
        let configuration = AgentConfiguration(agentID: "agent_123", tokenEndpoint: endpoint, voiceEnabled: true)

        do {
            _ = try await provider.credentials(for: configuration, appSecret: nil)
            XCTFail("the request succeeded")
        } catch {
            XCTAssertEqual(error as? AgentConfigurationError, .tokenRequestFailed(.unreachable))
        }

        let lines = logLines().filter { $0.contains("token.unreachable") }
        XCTAssertEqual(lines.count, 1, "\(logLines().suffix(5))")
        let code = "error_code=\(URLError.notConnectedToInternet.rawValue)"
        XCTAssertTrue(lines.first?.contains(code) == true, "\(lines)")
        XCTAssertFalse(logLines().joined().contains("example.test"), "the endpoint's host was logged")
    }
}
