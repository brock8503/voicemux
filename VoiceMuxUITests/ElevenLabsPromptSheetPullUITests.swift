import XCTest

/// The Agent Prompt page inside Settings opened over a terminal, as a sheet: pulling the sheet down with an edit leaves
/// the way Back does, saving first and asking during a conflict, then closes Settings.
final class ElevenLabsPromptSheetPullUITests: AgentUITestCase {
    private var promptText: XCUIElement { app.textViews["elevenlabs.prompt.text"] }
    private var firstMessage: XCUIElement { app.textFields["elevenlabs.prompt.firstMessage"] }
    private var promptRow: XCUIElement { app.buttons["elevenlabs.settings.prompt"] }

    private func openSettingsFromTerminal() {
        let button = app.buttons["terminal.navigation"]
        XCTAssertTrue(button.waitToExist(timeout: 20), "no terminal navigation")
        button.tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        let settings = app.buttons["terminal.navigation.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 2), "no Settings on the servers")
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        XCTAssertTrue(scrollSettings { isTappableInSettings(promptRow) }, "the Agent Prompt row isn't on screen")
        promptRow.tap()
        XCTAssertTrue(promptText.waitToExist(timeout: 10), "the prompt didn't load")
    }

    private func openEditedFromTerminal(agent: String) {
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_KEY"] = "saved"
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_AGENT"] = agent
        launchWithAgentScript("echo")
        openSettingsFromTerminal()
        firstMessage.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        firstMessage.typeText(" Go.")
    }

    /// Pulls the sheet down by its navigation bar.
    private func pullSheetDown() {
        let bar = app.navigationBars.firstMatch
        let top = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    }

    func testPullingSettingsDownWithAnEditSavesAndClosesIt() {
        openEditedFromTerminal(agent: "ok")
        pullSheetDown()
        XCTAssertTrue(promptText.waitForNonExistence(timeout: 10), "the page is still there")
        XCTAssertTrue(settingsForm.waitForNonExistence(timeout: 5), "Settings didn't close")
        openSettingsFromTerminal()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.", "the pull didn't save")
    }

    func testPullingSettingsDownDuringAConflictStaysThenAsks() {
        openEditedFromTerminal(agent: "conflict")
        pullSheetDown()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitToExist(timeout: 5), "no conflict")
        XCTAssertTrue(promptText.exists, "Settings closed on a conflict")
        pullSheetDown()
        let discard = app.buttons["elevenlabs.prompt.leave.discard"].firstMatch
        XCTAssertTrue(discard.waitToExist(timeout: 3), "a pull during a conflict didn't ask")
        discard.tap()
        XCTAssertTrue(settingsForm.waitForNonExistence(timeout: 5), "Settings didn't close after Discard")
    }

    /// Back on Settings after the page let go of its sheet in the same moment it was popped: Settings' own pull works.
    private func assertSettingsPullsClosed() {
        XCTAssertTrue(promptText.waitForNonExistence(timeout: 5), "the page is still there")
        XCTAssertTrue(promptRow.waitToExist(timeout: 5), "not back on Settings")
        pullSheetDown()
        XCTAssertTrue(settingsForm.waitForNonExistence(timeout: 5), "Settings can't be pulled closed")
    }

    func testPullingSettingsDownAfterDiscardingAConflictClosesIt() {
        openEditedFromTerminal(agent: "conflict")
        let back = app.buttons["elevenlabs.prompt.back"]
        back.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitToExist(timeout: 5), "no conflict")
        back.tap()
        let discard = app.buttons["elevenlabs.prompt.leave.discard"].firstMatch
        XCTAssertTrue(discard.waitToExist(timeout: 3), "Back during a conflict didn't ask")
        discard.tap()
        assertSettingsPullsClosed()
    }

    func testPullingSettingsDownAfterLeavingWithoutSavingClosesIt() {
        openEditedFromTerminal(agent: "refuses")
        app.buttons["elevenlabs.prompt.back"].tap()
        let leave = app.buttons["elevenlabs.prompt.leaveWithoutSaving"]
        XCTAssertTrue(leave.waitToExist(timeout: 5), "no Leave Without Saving after a refused save")
        leave.tap()
        assertSettingsPullsClosed()
    }
}
