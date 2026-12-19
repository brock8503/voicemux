import XCTest
@testable import VoiceMux

/// The terminal compose bar's dictation while the agent has the microphone. The bar's mic is
/// `.disabled(!allowsDictation)`, with `allowsDictation = allowsInput && !composer.isDictationBlocked`
/// (GhosttyComposeBar), and its composer is the root model's `composer`, which `AgentAudioCoordinator` blocks.
/// Replaces the retired UI test AgentUITests.testComposerDictationIsOffWhileVoiceIsLive (the press on the mic is view
/// code).
@MainActor
final class ComposerDictationJourneyTests: XCTestCase {
    func testComposerDictationIsOffWhileVoiceIsLive() async throws {
        let journey = try await makeAgentJourney(
            script: "voice-captions",
            controlReplies: ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        )
        await journey.openSession()
        await journey.model.agentAudio.startVoice()
        let live = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(live, "\(journey.model.agent.phase)")

        // As the UI test: voice swiped down to the drawer, the drawer closed, the compose bar opened.
        AgentVoiceTerminal.shown.leave(journey.model.agent, to: .expanded)
        journey.model.agent.presentation = .docked
        XCTAssertTrue(journey.model.composer.isDictationBlocked, "the compose bar's mic is on while voice is live")

        await journey.model.agent.end()
        let freed = await journey.waitUntil { !journey.model.composer.isDictationBlocked }
        XCTAssertTrue(freed, "the compose bar's mic stayed off after voice ended")
    }
}
