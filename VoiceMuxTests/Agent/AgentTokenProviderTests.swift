import XCTest
@testable import VoiceMux

final class AgentTokenStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var captured: URLRequest?
    nonisolated(unsafe) static var capturedBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = self.request
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            Self.capturedBody = data
            request.httpBodyStream = nil
        } else {
            Self.capturedBody = request.httpBody
        }
        Self.captured = request
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class AgentTokenProviderTests: XCTestCase {
    private let endpoint = URL(string: "https://example.test/agent/token")!

    override func setUp() {
        super.setUp()
        AgentTokenStubProtocol.handler = nil
        AgentTokenStubProtocol.captured = nil
        AgentTokenStubProtocol.capturedBody = nil
    }

    private func makeProvider() -> AgentTokenProvider {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AgentTokenStubProtocol.self]
        return AgentTokenProvider(session: URLSession(configuration: config))
    }

    private var configuration: AgentConfiguration {
        AgentConfiguration(agentID: "agent_123", tokenEndpoint: endpoint, voiceEnabled: true)
    }

    private func respond(status: Int = 200, body: String) {
        let url = endpoint
        AgentTokenStubProtocol.handler = { _ in
            (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    func testPostsAgentIDWithBearerHeader() async throws {
        respond(body: #"{"token":"t"}"#)
        _ = try await makeProvider().token(for: configuration, appSecret: "s3cret")
        let request = try XCTUnwrap(AgentTokenStubProtocol.captured)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer s3cret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(AgentTokenStubProtocol.capturedBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["agent_id": "agent_123"])
    }

    func testOmitsAuthorizationHeaderWithoutSecret() async throws {
        respond(body: #"{"token":"t"}"#)
        _ = try await makeProvider().token(for: configuration, appSecret: nil)
        XCTAssertNil(AgentTokenStubProtocol.captured?.value(forHTTPHeaderField: "Authorization"))
    }

    func testParsesTokenFromJSON() async throws {
        respond(body: #"{"token":"conv-token"}"#)
        let token = try await makeProvider().token(for: configuration, appSecret: nil)
        XCTAssertEqual(token, "conv-token")
    }

    func testCredentialsIncludeSignedURLWhenPresent() async throws {
        respond(body: #"{"token":"t","signed_url":"wss://example.test/sig"}"#)
        let creds = try await makeProvider().credentials(for: configuration, appSecret: nil)
        XCTAssertEqual(creds, AgentConversationCredentials(token: "t", signedURL: "wss://example.test/sig"))
    }

    func testCredentialsSignedURLNilWhenAbsent() async throws {
        respond(body: #"{"token":"t"}"#)
        let creds = try await makeProvider().credentials(for: configuration, appSecret: nil)
        XCTAssertEqual(creds, AgentConversationCredentials(token: "t", signedURL: nil))
    }

    func testUnauthorizedOrForbiddenIsTheSecretRefused() async {
        respond(status: 401, body: #"{"token":"t"}"#)
        await assertFails(.tokenRequestFailed(.secretRefused(status: 401)))
        respond(status: 403, body: "")
        await assertFails(.tokenRequestFailed(.secretRefused(status: 403)))
    }

    func testOtherStatusIsReportedWithItsCode() async {
        respond(status: 500, body: "")
        await assertFails(.tokenRequestFailed(.answered(status: 500)))
        respond(status: 404, body: "")
        await assertFails(.tokenRequestFailed(.answered(status: 404)))
    }

    func testMalformedJSONThrowsTokenRequestFailed() async {
        respond(body: "not json")
        await assertFails(.tokenRequestFailed(.noToken))
    }

    func testMissingOrEmptyTokenThrows() async {
        respond(body: #"{"signed_url":"wss://x"}"#)
        await assertFails(.tokenRequestFailed(.noToken))
        respond(body: #"{"token":""}"#)
        await assertFails(.tokenRequestFailed(.noToken))
    }

    func testNoNetworkOrTimeoutIsUnreachable() async {
        AgentTokenStubProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        await assertFails(.tokenRequestFailed(.unreachable))
        AgentTokenStubProtocol.handler = { _ in throw URLError(.timedOut) }
        await assertFails(.tokenRequestFailed(.unreachable))
    }

    func testMissingEndpointThrowsMissingAgent() async {
        let config = AgentConfiguration(agentID: "a", tokenEndpoint: nil, voiceEnabled: false)
        do {
            _ = try await makeProvider().token(for: config, appSecret: nil)
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentConfigurationError, .missingAgent)
        }
    }

    func testRedactsSecretsInDescriptions() {
        let creds = AgentConversationCredentials(token: "tok-SECRET", signedURL: "wss://sig-SECRET")
        for text in [String(describing: creds), String(reflecting: creds)] {
            XCTAssertFalse(text.contains("tok-SECRET"))
            XCTAssertFalse(text.contains("sig-SECRET"))
        }
        XCTAssertTrue(String(describing: AgentConversationCredentials(token: "t", signedURL: nil)).contains("signedURL: nil"))
    }

    func testRejectsNonHTTPSEndpointWithoutRequest() async {
        respond(body: #"{"token":"t"}"#)
        let config = AgentConfiguration(agentID: "a", tokenEndpoint: URL(string: "http://example.test/t"), voiceEnabled: false)
        do {
            _ = try await makeProvider().token(for: config, appSecret: "s")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentConfigurationError, .tokenRequestFailed(.notHTTPS))
        }
        XCTAssertNil(AgentTokenStubProtocol.captured)
    }

    func testRequestTimeoutIs15Seconds() async throws {
        respond(body: #"{"token":"t"}"#)
        _ = try await makeProvider().token(for: configuration, appSecret: nil)
        XCTAssertEqual(AgentTokenStubProtocol.captured?.timeoutInterval, 15)
    }

    func testRedirectIsFailure() async {
        let url = endpoint
        AgentTokenStubProtocol.handler = { _ in
            (HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                             headerFields: ["Location": "https://evil.test/t"])!, Data(#"{"token":"t"}"#.utf8))
        }
        do {
            _ = try await makeProvider().token(for: configuration, appSecret: "s")
            XCTFail("expected throw")
        } catch {
            XCTAssertEqual(error as? AgentConfigurationError, .tokenRequestFailed(.redirected))
        }
    }

    private func assertFails(_ expected: AgentConfigurationError, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await makeProvider().token(for: configuration, appSecret: nil)
            XCTFail("expected throw", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? AgentConfigurationError, expected, file: file, line: line)
        }
    }
}
