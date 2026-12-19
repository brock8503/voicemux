import XCTest
@testable import VoiceMux

/// Fast twins of the agent UI tests about outlining what the agent acts on (AgentUITests). The outline's place on
/// screen and its frame are the UI tests' to check; these check the highlight the overlay draws from.
@MainActor
final class HighlightJourneyTests: XCTestCase {
    private static let activityWindows: [SimulatedTmuxServer.Window] = [
        .init(id: 0, index: 0, name: "window-0", panes: [0, 1]),
        .init(id: 1, index: 3, name: "logs", panes: [4]),
    ]

    private func actions(_ journey: AgentJourney) -> [AgentHighlight] {
        journey.model.agentHighlights.highlights.filter { $0.style == .action }
    }

    /// Replaces the retired UI test AgentUITests.testReadPaneOutlinesFocusedPaneWithVerb: read_pane outlines the
    /// focused pane, saying "reading", and draws no approval outline.
    func testReadPaneOutlinesFocusedPaneWithVerb() async throws {
        let journey = try await makeAgentJourney(
            script: "activity-highlight",
            environment: [AgentHighlightModel.lingerEnvironmentKey: "5000"],
            controlReplies: ["readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false]]
        )
        await journey.openSession()
        await journey.launch()
        await journey.model.agent.send("what's on screen")
        let outlined = await journey.waitUntil { !self.actions(journey).isEmpty }
        XCTAssertTrue(outlined, "calls: \(journey.controlCalls)")
        let highlight = try XCTUnwrap(actions(journey).first)
        XCTAssertEqual(highlight.target, .pane("%0"))
        XCTAssertEqual(highlight.verb, "reading")
        XCTAssertFalse(journey.model.agentHighlights.highlights.contains { $0.style == .approval }, "an approval outline was drawn")
    }

    /// Replaces the retired UI test AgentUITests.testNewWindowPulsesItsTab: new_window outlines the new window's tab
    /// (index 1, the first free one), says "new window", and shows that window; no pane is outlined.
    func testNewWindowPulsesItsTab() async throws {
        let journey = try await makeAgentJourney(
            script: "activity-highlight",
            windows: Self.activityWindows,
            environment: [AgentHighlightModel.lingerEnvironmentKey: "5000", "VOICEMUX_UI_TEST_AGENT_TYPE_FREELY": "1"]
        )
        await journey.openSession()
        await journey.launch()
        await journey.model.agent.send("open a tests window")
        let outlined = await journey.waitUntil { self.actions(journey).contains { $0.windowKey == "1" } }
        XCTAssertTrue(outlined, "highlights: \(actions(journey)); calls: \(journey.controlCalls)")
        let tab = try XCTUnwrap(actions(journey).first { $0.windowKey == "1" })
        XCTAssertEqual(tab.verb, "new window")
        XCTAssertEqual(tab.animation, .tabPulse)
        guard case .terminal(let terminal) = journey.control.screen else { return XCTFail("not on the terminal") }
        XCTAssertNotEqual(terminal.windows.first { $0.id == terminal.focusedWindow }?.name, "window-0", "the new window isn't on screen")
        XCTAssertFalse(actions(journey).contains { if case .pane = $0.target { true } else { false } }, "a pane was outlined")
    }
}
