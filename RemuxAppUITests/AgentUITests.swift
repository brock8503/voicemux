import XCTest

final class AgentUITests: AgentUITestCase {
    func testHarnessLaunchesScriptedAgent() {
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["terminal.toolbar-key.0"].exists)
        XCTAssertEqual(transportLog(), [])
    }

    func testLaunchButtonStartsScriptedConversation() {
        launchWithAgentScript("live-on-start")
        app.buttons["agent.launch"].tap()
        XCTAssertTrue(app.otherElements["agent.dock"].waitForExistence(timeout: 3))
        let probe = app.descendants(matching: .any)["agent.debug.transport"].firstMatch
        let started = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value CONTAINS %@", "start(text)"),
            object: probe
        )
        XCTAssertEqual(XCTWaiter().wait(for: [started], timeout: 5), .completed, "transport log: \(transportLog())")
    }

    func testAgentSettingsFieldsExist() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        let agentID = app.textFields["agent.settings.agent-id"]
        for _ in 0..<6 where !agentID.exists { form.swipeUp() }
        XCTAssertTrue(agentID.waitForExistence(timeout: 2))
        XCTAssertTrue(app.textFields["agent.settings.token-endpoint"].exists)
        XCTAssertTrue(app.secureTextFields["agent.settings.app-secret"].exists)
        XCTAssertTrue(app.switches["agent.settings.voice"].exists)
        XCTAssertTrue(app.buttons["agent.settings.save"].exists)
    }
}
