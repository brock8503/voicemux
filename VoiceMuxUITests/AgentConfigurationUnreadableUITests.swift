import XCTest

/// With the agent's configuration unreadable, the drawer says it couldn't read it, not that the agent isn't set
/// up, and Agent Settings says so too and won't save fields that never loaded.
final class AgentConfigurationUnreadableUITests: AgentUITestCase {
    func testTheDrawerAndAgentSettingsSayTheSettingsCouldNotBeRead() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_CONFIG"] = "unreadable"
        app.launch()
        let bar = app.buttons["agent.ask-bar.text"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()

        let title = app.staticTexts["agent.setup.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 3), "the drawer has no notice")
        XCTAssertEqual(title.label, "Couldn’t read the agent’s settings")
        let retry = app.buttons["agent.setup.retry"]
        XCTAssertTrue(retry.isHittable, "no Try Again")
        retry.tap()
        XCTAssertTrue(title.exists, "a read that still fails lost the notice")

        app.buttons["agent.setup.open"].tap()
        let notice = app.descendants(matching: .any)["agent.settings.unreadable"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "Agent Settings doesn't say the settings couldn't be read")
        let agentID = app.textFields["agent.settings.agent-id"]
        let form = app.collectionViews["settings.form"]
        for _ in 0..<6 where !agentID.exists || !agentID.isHittable { form.swipeUp() }
        XCTAssertFalse(app.buttons["agent.settings.save"].exists, "the Agent section still has Save")
        agentID.tap()
        agentID.typeText("x\n")
        XCTAssertFalse(
            app.staticTexts["agent.settings.saved"].waitToExist(timeout: 2),
            "a field left saved over settings it never read"
        )
    }

    func testTheVoiceScreenSaysTheSettingsCouldNotBeRead() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_CONFIG"] = "unreadable"
        app.launch()
        let orb = app.buttons["agent.ask-bar.voice"]
        XCTAssertTrue(orb.waitForExistence(timeout: 5))
        orb.tap()

        let caption = app.staticTexts["agent.voice.caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "the voice screen has no caption")
        XCTAssertTrue(
            caption.label.hasPrefix("Couldn’t read the agent’s settings."), "the caption says: \(caption.label)"
        )
        XCTAssertTrue(app.buttons["agent.voice.setup.retry"].isHittable, "no Try Again")
        XCTAssertTrue(app.buttons["agent.voice.setup.open"].isHittable, "no Agent Settings")
    }
}
