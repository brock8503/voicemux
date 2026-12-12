import XCTest

/// Settings' Agent section: its fields, and a private agent's behind their switch.
final class AgentSettingsUITests: AgentUITestCase {
    func testAgentSettingsFieldsExist() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        // The Agent section runs past the bottom of the screen, so each control is scrolled to in turn.
        func reach(_ control: XCUIElement) {
            for _ in 0..<6 where !control.exists || !control.isHittable { form.swipeUp() }
            XCTAssertTrue(control.waitForExistence(timeout: 2), "\(control) is missing")
        }
        reach(app.textFields["agent.settings.agent-id"])
        // A private agent's fields show only with its switch on.
        let endpoint = app.textFields["agent.settings.token-endpoint"]
        XCTAssertFalse(endpoint.exists, "the token endpoint shows for a public agent")
        let privateAgent = app.switches["agent.settings.private"]
        reach(privateAgent)
        // At the switch's end: a tap on its label row lands on the note.
        privateAgent.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        for control in [
            endpoint, app.secureTextFields["agent.settings.app-secret"], app.switches["agent.settings.voice"],
            app.buttons["agent.settings.save"],
        ] {
            reach(control)
        }
    }
}
