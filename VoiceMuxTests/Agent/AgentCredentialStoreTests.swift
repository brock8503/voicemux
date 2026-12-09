import XCTest
import Security
@testable import VoiceMux

final class AgentCredentialStoreTests: XCTestCase {
    /// The keychain store's tests make the keychain's synchronous calls, which wait on the simulator's security server.
    override func setUp() {
        super.setUp()
        armHangWatchdog(limit: 60, blocker: "a keychain call")
    }

    private let sample = AgentConfiguration(
        agentID: "agent_1",
        tokenEndpoint: URL(string: "https://example.test/token"),
        voiceEnabled: true
    )

    func testConfigurationSavedBeforeTheHostServerNameDecodesWithoutOne() throws {
        let json = Data(#"{"agentID":"a","voiceEnabled":true}"#.utf8)
        let configuration = try JSONDecoder().decode(AgentConfiguration.self, from: json)
        XCTAssertNil(configuration.hostServerName)
        var named = configuration
        named.hostServerName = "mac-mini"
        XCTAssertEqual(try JSONDecoder().decode(AgentConfiguration.self, from: JSONEncoder().encode(named)), named)
    }

    func testHostServerNameIsTrimmedAndEmptyIsUnset() {
        XCTAssertEqual(AgentConfiguration.hostServerName("  mac-mini \n"), "mac-mini")
        XCTAssertNil(AgentConfiguration.hostServerName("   "))
    }

    func testInMemoryStoreStartsEmpty() async throws {
        let store = InMemoryAgentCredentialStore()
        let loaded = try await store.loadConfiguration()
        let secret = try await store.appSecret()
        XCTAssertNil(loaded)
        XCTAssertNil(secret)
    }

    func testInMemoryStoreRoundTripsConfiguration() async throws {
        let store = InMemoryAgentCredentialStore()
        try await store.save(sample, appSecret: "s")
        let loaded = try await store.loadConfiguration()
        let secret = try await store.appSecret()
        XCTAssertEqual(loaded, sample)
        XCTAssertEqual(secret, "s")
    }

    func testInMemoryStoreSavingNilSecretClearsIt() async throws {
        let store = InMemoryAgentCredentialStore()
        try await store.save(sample, appSecret: "s")
        try await store.save(sample, appSecret: nil)
        let secret = try await store.appSecret()
        XCTAssertNil(secret)
    }

    func testInMemoryStorePreloaded() async throws {
        let store = InMemoryAgentCredentialStore(configuration: sample, appSecret: "x")
        let loaded = try await store.loadConfiguration()
        XCTAssertEqual(loaded, sample)
    }

    func testInMemoryStoreNormalizesEmptySecretToNil() async throws {
        let store = InMemoryAgentCredentialStore()
        try await store.save(sample, appSecret: "")
        let secret = try await store.appSecret()
        XCTAssertNil(secret)
    }

    func testDefaultServiceName() {
        XCTAssertEqual(KeychainAgentCredentialStore.defaultService, "io.github.brock8503.voicemux.agent-credentials")
    }

    private func makeKeychainStore() -> (KeychainAgentCredentialStore, String) {
        let service = "io.github.brock8503.voicemux.tests.agent-credentials.\(UUID().uuidString)"
        let store = KeychainAgentCredentialStore(service: service)
        addTeardownBlock { try? await store.deleteAll() }
        return (store, service)
    }

    private func accessibility(service: String, account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attrs = item as? [CFString: Any] else { return nil }
        return attrs[kSecAttrAccessible] as? String
    }

    func testKeychainStoreRoundTrip() async throws {
        let (store, _) = makeKeychainStore()
        do {
            try await store.save(sample, appSecret: "s3")
        } catch KeychainAgentCredentialStoreError.saveFailed(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("Keychain unavailable in this test host")
        }
        let loaded = try await store.loadConfiguration()
        let secret = try await store.appSecret()
        XCTAssertEqual(loaded, sample)
        XCTAssertEqual(secret, "s3")

        try await store.save(sample, appSecret: nil)
        let cleared = try await store.appSecret()
        XCTAssertNil(cleared)

        try await store.deleteAll()
        let gone = try await store.loadConfiguration()
        XCTAssertNil(gone)
    }

    func testKeychainItemsAreDeviceOnly() async throws {
        let (store, service) = makeKeychainStore()
        do {
            try await store.save(sample, appSecret: "s3")
        } catch KeychainAgentCredentialStoreError.saveFailed(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("Keychain unavailable in this test host")
        }
        let expected = kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        XCTAssertEqual(accessibility(service: service, account: KeychainAgentCredentialStore.defaultConfigurationAccount), expected)
        XCTAssertEqual(accessibility(service: service, account: KeychainAgentCredentialStore.defaultSecretAccount), expected)
    }
}
