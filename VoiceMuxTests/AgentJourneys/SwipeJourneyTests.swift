import SwiftUI
import XCTest
@testable import VoiceMux

/// Swiping the voice screen down to the drawer. The sheet reaching the medium detent asks
/// `AgentSheetDetents.change`, which `AgentSheetPresenter` applies; these journeys make that call and apply its answer,
/// as the presenter does. Each replaces a retired UI test (named in its doc comment); the swipe itself is the sheet's.
@MainActor
final class SwipeJourneyTests: XCTestCase {
    private static let readPaneReply: [String: Any] = [
        "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]
    ]

    private func log(_ journey: AgentJourney) -> [String] { journey.transport?.log ?? [] }

    /// The swipe from voice to the medium detent, as the sheet presenter answers it.
    private func swipeVoiceDown(_ journey: AgentJourney, file: StaticString = #filePath, line: UInt = #line) {
        let agent = journey.model.agent
        let change = AgentSheetDetents.change(
            to: .medium, presentation: agent.presentation, mode: agent.mode ?? .text, isLive: true,
            isComposerFocused: false
        )
        XCTAssertEqual(change, .present(.expanded), "swiping voice down asked for \(change)", file: file, line: line)
        if case .present(let next) = change { agent.presentation = next }
    }

    private func liveVoice(_ script: String) async throws -> AgentJourney {
        let journey = try await makeAgentJourney(script: script, controlReplies: Self.readPaneReply)
        await journey.openSession()
        await journey.model.agentAudio.startVoice()
        XCTAssertEqual(journey.model.agent.presentation, .voice)
        return journey
    }

    /// Replaces the retired UI test AgentUITests.testSwipeDownReturnsToDrawer: swiping voice down opens the drawer,
    /// which says the conversation is still connected, and nothing ends.
    func testSwipeDownReturnsToDrawer() async throws {
        let journey = try await liveVoice("voice-captions")
        let live = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(live, "\(journey.model.agent.phase)")
        swipeVoiceDown(journey)
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertEqual(AgentDrawerView.connectionDescription(journey.model.agent.phase), "connected")
        XCTAssertFalse(log(journey).contains("end"), "swiping down ended the conversation")
    }

    /// Replaces the retired UI test AgentUITests.testSwipeDownOnHomeOpensTheDrawerOnHome: after the agent goes Home,
    /// swiping voice down opens the drawer there without opening the terminal, and the conversation goes on.
    func testSwipeDownOnHomeOpensTheDrawerOnHome() async throws {
        let journey = try await liveVoice("voice-go-home")
        let home = await journey.waitUntil { journey.control.screen == .home }
        XCTAssertTrue(home, "screen: \(journey.control.screen)")
        swipeVoiceDown(journey)
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertEqual(journey.control.screen, .home, "the terminal opened")
        XCTAssertFalse(log(journey).contains("end"), "swiping down ended the conversation")
    }

    /// Replaces the retired UI test AgentUITests.testSwipingVoiceDownShowsTheDrawerAndKeepsTalking: the drawer shows
    /// with the conversation still in voice and connected, and docking it from there ends nothing.
    func testSwipingVoiceDownShowsTheDrawerAndKeepsTalking() async throws {
        let journey = try await liveVoice("voice-captions")
        let live = await agentWaitUntil { journey.model.agent.phase == .live }
        XCTAssertTrue(live, "\(journey.model.agent.phase)")
        swipeVoiceDown(journey)
        XCTAssertEqual(journey.model.agent.presentation, .expanded)
        XCTAssertEqual(journey.model.agent.mode, .voice, "the swipe left voice mode")
        XCTAssertEqual(AgentDrawerView.connectionDescription(journey.model.agent.phase), "connected")

        // The second swipe dismisses the drawer to the dock, which keeps the conversation going.
        journey.model.agent.presentation = .docked
        XCTAssertEqual(journey.model.agent.phase, .live)
        XCTAssertFalse(log(journey).contains("end"), "the swipe ended the conversation")
    }
}
