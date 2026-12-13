@testable import VoiceMux
import XCTest

/// A failed read of the agent's configuration isn't "not set up": the model says it couldn't read it, keeps a
/// configuration read before, logs it once, and clears it on the next good read.
@MainActor
final class AgentConfigurationUnreadableTests: XCTestCase {
    private let saved = AgentConfiguration(agentID: "saved-agent", tokenEndpoint: nil, voiceEnabled: true)

    func testAFailedReadAtLaunchIsUnreadableUntilAReadWorks() async {
        let harness = makeRootModelHarness(agentConfiguration: saved)
        await harness.agentCredentialStore.setFailsLoads(true)
        await harness.model.load()

        XCTAssertNil(harness.model.agentConfiguration)
        XCTAssertTrue(harness.model.agentConfigurationUnreadable)

        await harness.agentCredentialStore.setFailsLoads(false)
        await harness.model.reloadAgentConfigurationIfUnreadable()

        XCTAssertEqual(harness.model.agentConfiguration, saved)
        XCTAssertFalse(harness.model.agentConfigurationUnreadable)
    }

    func testAFailedReadKeepsTheConfigurationReadBefore() async {
        let harness = makeRootModelHarness(agentConfiguration: saved)
        await harness.model.load()
        await harness.agentCredentialStore.setFailsLoads(true)

        await harness.model.reloadAgentConfiguration()

        XCTAssertEqual(harness.model.agentConfiguration, saved, "a locked read dropped a working agent")
        XCTAssertFalse(harness.model.agentConfigurationUnreadable)
    }

    func testTheQuietRetryDoesNothingWithAConfigurationToUse() async {
        let harness = makeRootModelHarness(agentConfiguration: nil)
        await harness.model.load()
        try? await harness.agentCredentialStore.save(saved, appSecret: nil)

        await harness.model.reloadAgentConfigurationIfUnreadable()

        XCTAssertNil(harness.model.agentConfiguration, "a quiet retry ran with nothing unreadable")
    }

    func testARunOfFailedReadsIsLoggedOnce() async {
        let logStore = VoiceMuxLogger.shared.store
        logStore.clear()
        let harness = makeRootModelHarness(agentConfiguration: saved)
        await harness.agentCredentialStore.setFailsLoads(true)
        await harness.model.load()
        await harness.model.reloadAgentConfiguration()
        await harness.model.reloadAgentConfiguration()
        await harness.agentCredentialStore.setFailsLoads(false)
        await harness.model.reloadAgentConfiguration()

        logStore.flush()
        let log = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertEqual(log.components(separatedBy: "configuration.loadFailed").count - 1, 1, log)
        XCTAssertTrue(log.contains("configuration.loadRecovered"), log)
    }
}
