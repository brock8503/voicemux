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

    func testHarnessRecordsControlCalls() {
        launchWithAgentScript("live-on-start", recordControl: true)
        app.buttons["agent.launch"].tap()
        XCTAssertTrue(waitForTransportLog(containing: "start(text)", timeout: 5), "transport log: \(transportLog())")
        XCTAssertEqual(recordedControlCalls(), [])
        XCTAssertTrue(app.descendants(matching: .any)["agent.debug.calls"].firstMatch.exists)
    }

    func testAgentSettingsFieldsExist() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        // The Agent section runs past the bottom of the screen, so each control is scrolled to in turn.
        let controls = [
            app.textFields["agent.settings.agent-id"],
            app.textFields["agent.settings.token-endpoint"],
            app.secureTextFields["agent.settings.app-secret"],
            app.switches["agent.settings.voice"],
            app.buttons["agent.settings.save"],
        ]
        for control in controls {
            for _ in 0..<6 where !control.exists || !control.isHittable { form.swipeUp() }
            XCTAssertTrue(control.waitForExistence(timeout: 2), "\(control) is missing")
        }
    }

    func testDebugWidgetLauncherAppearsWhenEnabled() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["Open agent widget"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["agent.launch"].exists)
    }

    func testDebugWidgetTurnedOffRemovesOverlayAndRestoresLaunchButton() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchWithAgentScript("live-on-start")
        XCTAssertTrue(app.buttons["Open agent widget"].waitForExistence(timeout: 3))

        app.buttons["terminal.home"].tap()
        app.buttons["library.settings"].tap()
        let form = app.collectionViews["settings.form"]
        XCTAssertTrue(form.waitForExistence(timeout: 3))
        let toggle = app.switches["agent.debug.widget"]
        for _ in 0..<8 where !toggle.exists || !toggle.isHittable { form.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 2))
        toggle.switches.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()

        let resume = app.descendants(matching: .any)["library.active-session.show"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(app.buttons["agent.launch"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open agent widget"].exists)
    }

    func testDebugWidgetShowsSetupNoteWithoutAgentConfiguration() {
        app.launchArguments += ["-agent.debug.useSDKWidget", "YES"]
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.staticTexts["Set up the agent in Settings first."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Open agent widget"].exists)
    }
}
