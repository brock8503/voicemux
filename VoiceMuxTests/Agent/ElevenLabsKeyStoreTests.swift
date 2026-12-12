import Security
import XCTest
@testable import VoiceMux

final class ElevenLabsKeyStoreTests: XCTestCase {
    /// The keychain store's tests make the keychain's synchronous calls, which wait on the simulator's security server.
    override func setUp() {
        super.setUp()
        armHangWatchdog(limit: 60, blocker: "a keychain call")
    }

    private func makeKeychainStore() -> (KeychainAgentCredentialStore, String) {
        let service = "io.github.brock8503.voicemux.tests.elevenlabs-key.\(UUID().uuidString)"
        let store = KeychainAgentCredentialStore(service: service)
        addTeardownBlock { try? await store.deleteAll() }
        return (store, service)
    }

    private func savingOrSkipping(_ key: String, in store: KeychainAgentCredentialStore) async throws {
        do {
            try await store.saveAPIKey(key)
        } catch KeychainAgentCredentialStoreError.saveFailed(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("Keychain unavailable in this test host")
        }
    }

    private func attributes(service: String) -> [CFString: Any]? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: KeychainAgentCredentialStore.apiKeyAccount,
            kSecAttrSynchronizable: kSecAttrSynchronizableAny,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? [CFString: Any]
    }

    func testKeychainKeyRoundTripsTrimmedAndRemoves() async throws {
        let (store, _) = makeKeychainStore()
        let none = try await store.apiKey()
        XCTAssertNil(none)
        try await savingOrSkipping("  sk_test_key\n", in: store)
        let saved = try await store.apiKey()
        XCTAssertEqual(saved, "sk_test_key")
        try await store.removeAPIKey()
        let removed = try await store.apiKey()
        XCTAssertNil(removed)
        try await store.removeAPIKey()
    }

    func testKeychainKeyIsThisDeviceOnlyAndNotSynchronized() async throws {
        let (store, service) = makeKeychainStore()
        try await savingOrSkipping("sk_test_key", in: store)
        let found = try XCTUnwrap(attributes(service: service))
        XCTAssertEqual(found[kSecAttrAccessible] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertNotEqual(found[kSecAttrSynchronizable] as? Bool, true)
    }

    func testKeyIsItsOwnItemBesideTheAgentSettings() async throws {
        let (store, _) = makeKeychainStore()
        let configuration = AgentConfiguration(agentID: "agent_1", tokenEndpoint: nil, voiceEnabled: true)
        try await savingOrSkipping("sk_test_key", in: store)
        try await store.save(configuration, appSecret: nil)
        let afterSave = try await store.apiKey()
        XCTAssertEqual(afterSave, "sk_test_key", "saving the agent settings without a secret leaves the key")
        try await store.removeAPIKey()
        let kept = try await store.loadConfiguration()
        XCTAssertEqual(kept, configuration, "removing the key leaves the agent settings")
    }

    func testEmptyKeyIsRefused() async throws {
        let (store, _) = makeKeychainStore()
        do {
            try await store.saveAPIKey(" \n")
            XCTFail("an empty key was kept")
        } catch {
            XCTAssertEqual(error as? ElevenLabsKeyStoreError, .emptyKey)
        }
        let memory = InMemoryElevenLabsKeyStore()
        do {
            try await memory.saveAPIKey("")
            XCTFail("an empty key was kept")
        } catch {
            XCTAssertEqual(error as? ElevenLabsKeyStoreError, .emptyKey)
        }
    }

    func testInMemoryStoreRoundTrips() async throws {
        let store = InMemoryElevenLabsKeyStore(apiKey: " k ")
        let preloaded = try await store.apiKey()
        XCTAssertEqual(preloaded, "k")
        try await store.saveAPIKey("k2")
        let saved = try await store.apiKey()
        XCTAssertEqual(saved, "k2")
        try await store.removeAPIKey()
        let removed = try await store.apiKey()
        XCTAssertNil(removed)
    }

    func testSavingAndRemovingLogTheEventsAndNeverTheKey() async throws {
        let logStore = VoiceMuxLogger.shared.store
        logStore.clear()
        let store = InMemoryElevenLabsKeyStore()
        try await store.saveAPIKey("sk_sentinel_key_123")
        try await store.removeAPIKey()
        logStore.flush()
        let log = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains("elevenlabs.key.saved"), log)
        XCTAssertTrue(log.contains("elevenlabs.key.removed"), log)
        XCTAssertFalse(log.contains("sk_sentinel_key_123"), log)
    }
}
