#if DEBUG
import XCTest
@testable import VoiceMux

final class DevAgentSeededCredentialStoreTests: XCTestCase {
    func testSeedsAndPersistsWhenSettingsAreEmpty() async throws {
        let base = InMemoryAgentCredentialStore()
        let store = DevAgentSeededCredentialStore.wrap(base, environment: ["VOICEMUX_DEV_AGENT_ID": "agent_abc-1"])
        let loaded = try await store.loadConfiguration()
        XCTAssertEqual(loaded?.agentID, "agent_abc-1")
        XCTAssertNil(loaded?.tokenEndpoint)
        let persisted = try await base.loadConfiguration()
        XCTAssertEqual(persisted?.agentID, "agent_abc-1")
    }

    func testExistingSettingsWin() async throws {
        let existing = AgentConfiguration(agentID: "agent_saved", tokenEndpoint: nil, voiceEnabled: false)
        let base = InMemoryAgentCredentialStore(configuration: existing)
        let store = DevAgentSeededCredentialStore.wrap(base, environment: ["VOICEMUX_DEV_AGENT_ID": "agent_other"])
        let loaded = try await store.loadConfiguration()
        XCTAssertEqual(loaded, existing)
    }

    func testNoOrInvalidIDLeavesTheBaseStore() async throws {
        let base = InMemoryAgentCredentialStore()
        for environment in [[:], ["VOICEMUX_DEV_AGENT_ID": "  "], ["VOICEMUX_DEV_AGENT_ID": "agent x;rm"]] {
            let store = DevAgentSeededCredentialStore.wrap(base, environment: environment)
            XCTAssertTrue(store as AnyObject === base as AnyObject)
        }
    }
}
#endif
