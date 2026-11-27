import XCTest
@testable import VoiceMux

final class LiveAgentConfigurationTests: XCTestCase {
    private func parse(_ json: String) -> (configuration: AgentConfiguration, appSecret: String?)? {
        LiveAgentConfiguration.parse(Data(json.utf8))
    }

    func testParsesAllThreeKeys() throws {
        let parsed = try XCTUnwrap(parse(#"{"agent_id":"agent_1","token_endpoint":"https://example.test/token","app_secret":"s3"}"#))
        XCTAssertEqual(parsed.configuration.agentID, "agent_1")
        XCTAssertEqual(parsed.configuration.tokenEndpoint, URL(string: "https://example.test/token"))
        XCTAssertTrue(parsed.configuration.voiceEnabled)
        XCTAssertEqual(parsed.appSecret, "s3")
    }

    func testAppSecretIsOptional() throws {
        let parsed = try XCTUnwrap(parse(#"{"agent_id":"a","token_endpoint":"https://example.test/t"}"#))
        XCTAssertNil(parsed.appSecret)
    }

    func testMalformedJSONIsNil() {
        XCTAssertNil(parse("{not json"))
        XCTAssertNil(parse(""))
        XCTAssertNil(parse(#"["agent_id"]"#))
    }

    func testMissingOrEmptyKeysAreNil() {
        XCTAssertNil(parse(#"{"token_endpoint":"https://example.test/t"}"#))
        XCTAssertNil(parse(#"{"agent_id":"  ","token_endpoint":"https://example.test/t"}"#))
        XCTAssertNil(parse(#"{"agent_id":"a","token_endpoint":""}"#))
        XCTAssertNil(parse(#"{"agent_id":1,"token_endpoint":"https://example.test/t"}"#))
    }

    func testTokenEndpointMustBeAnAbsoluteURL() {
        XCTAssertNil(parse(#"{"agent_id":"a","token_endpoint":"not a url"}"#))
        XCTAssertNil(parse(#"{"agent_id":"a","token_endpoint":"/relative"}"#))
    }

    func testNoStoreWhenTheEnvironmentNamesNoFile() {
        XCTAssertNil(LiveAgentConfiguration.credentialStore(environment: [:]))
        XCTAssertNil(LiveAgentConfiguration.credentialStore(environment: ["VOICEMUX_LIVE_AGENT_CONFIG": ""]))
    }

    func testMissingFileGivesAnEmptyStoreNotTheKeychainFallback() async throws {
        let store = try XCTUnwrap(LiveAgentConfiguration.credentialStore(environment: ["VOICEMUX_LIVE_AGENT_CONFIG": "/nonexistent/x.json"]))
        let configuration = try await store.loadConfiguration()
        let secret = try await store.appSecret()
        XCTAssertNil(configuration)
        XCTAssertNil(secret)
    }

    func testMalformedFileGivesAnEmptyStoreNotTheKeychainFallback() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-agent-\(UUID().uuidString).json")
        try Data(#"{"token_endpoint":"https://example.test/t"}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try XCTUnwrap(LiveAgentConfiguration.credentialStore(environment: [
            "VOICEMUX_LIVE_AGENT_CONFIG": url.path,
            "VOICEMUX_LIVE_AGENT_TOKEN_ENDPOINT": "https://example.test/t",
        ]))
        let configuration = try await store.loadConfiguration()
        let secret = try await store.appSecret()
        XCTAssertNil(configuration)
        XCTAssertNil(secret)
    }

    func testFileParserMatchesTheAppParser() {
        XCTAssertEqual(
            LiveAgentConfigurationFile.parse(Data(#"{"agent_id":"a","token_endpoint":"https://example.test/t","app_secret":"s"}"#.utf8)),
            LiveAgentConfigurationFile.Values(agentID: "a", tokenEndpoint: URL(string: "https://example.test/t"), appSecret: "s")
        )
        XCTAssertNil(LiveAgentConfigurationFile.parse(Data("{".utf8)))
    }

    func testStoreHoldsTheFileAndTheEndpointOverride() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-agent-\(UUID().uuidString).json")
        try Data(#"{"agent_id":"a","token_endpoint":"https://example.test/t","app_secret":"s"}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try XCTUnwrap(LiveAgentConfiguration.credentialStore(environment: [
            "VOICEMUX_LIVE_AGENT_CONFIG": url.path,
            "VOICEMUX_LIVE_AGENT_TOKEN_ENDPOINT": "http://127.0.0.1:1/token",
        ]))
        let configuration = try await store.loadConfiguration()
        XCTAssertEqual(configuration?.tokenEndpoint, URL(string: "http://127.0.0.1:1/token"))
        let secret = try await store.appSecret()
        XCTAssertEqual(secret, "s")
    }

    func testMissingTokenEndpointMeansAPublicAgent() throws {
        let parsed = try XCTUnwrap(parse(#"{"agent_id":"agent_pub"}"#))
        XCTAssertEqual(parsed.configuration.agentID, "agent_pub")
        XCTAssertNil(parsed.configuration.tokenEndpoint)
        XCTAssertNil(parsed.appSecret)
    }
}
