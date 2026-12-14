import XCTest

/// The agent's compose button beside the orb, at a terminal's bottom right: its label and identifier stay as the
/// icon changes, and it starts a text conversation with the agent.
@MainActor
final class AgentComposeButtonUITests: AgentUITestCase {
    func testTheAgentsComposeButtonKeepsItsLabelAndOpensTheAgent() {
        launchWithAgentScript("live-on-start")
        let compose = app.buttons["agent.dock"]
        XCTAssertTrue(compose.waitToExist(timeout: 5), "no agent compose button on the terminal")
        XCTAssertTrue(app.buttons["terminal.composer.toggle"].exists, "the keyboard's composer button is missing")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "agent-compose-button"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertEqual(compose.label, "Ask VoiceMux")
        startAgentDocked()
    }
}
