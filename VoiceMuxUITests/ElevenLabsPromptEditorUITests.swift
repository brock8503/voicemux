import XCTest

/// Settings' Agent Prompt page, against a stand-in ElevenLabs agent (`VOICEMUX_UI_TEST_ELEVENLABS_AGENT`).
final class ElevenLabsPromptEditorUITests: AgentUITestCase {
    private func openEditor(agent: String = "ok") {
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_KEY"] = "saved"
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_AGENT"] = agent
        launchWithAgentScript("echo", opensTerminal: false)
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Agent Prompt row isn't on screen")
        row.tap()
        XCTAssertTrue(promptText.waitForExistence(timeout: 10), "the prompt didn't load")
    }

    private var promptText: XCUIElement { app.textViews["elevenlabs.prompt.text"] }
    private var firstMessage: XCUIElement { app.textFields["elevenlabs.prompt.firstMessage"] }
    private var saveButton: XCUIElement { app.buttons["elevenlabs.prompt.save"] }

    /// Types `text` at the end of the first message: a tap on its trailing edge puts the cursor there.
    private func editFirstMessage(_ text: String) {
        firstMessage.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        firstMessage.typeText(text)
    }

    func testTheLoadedPromptSavesOnceEditedAndRevertTakesTheEditBack() {
        openEditor()
        XCTAssertTrue((promptText.value as? String ?? "").contains("You are the voice of VoiceMux"))
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(saveButton.isEnabled, "Save is on with nothing edited")
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.alsoSent"].exists, "no Also Sent by VoiceMux")

        editFirstMessage(" Go.")
        XCTAssertTrue(saveButton.isEnabled)
        let revert = app.buttons["elevenlabs.prompt.revert"]
        XCTAssertTrue(revert.exists, "no Revert while edited")
        revert.tap()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(revert.exists)

        editFirstMessage(" Go.")
        saveButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saved"].waitForExistence(timeout: 5), "not saved")
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
        XCTAssertFalse(saveButton.isEnabled)
        XCTAssertFalse(app.buttons["elevenlabs.prompt.revert"].exists)
    }

    func testASlowSaveShowsSavingAndLocksTheFields() {
        openEditor(agent: "slow")
        editFirstMessage(" Go.")
        saveButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.savingNote"].waitForExistence(timeout: 3), "no Saving note")
        XCTAssertFalse(app.buttons["elevenlabs.prompt.revert"].isEnabled)
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saved"].waitForExistence(timeout: 8), "not saved")
    }

    func testARefusedSaveSaysWhyAndKeepsTheEdit() {
        openEditor(agent: "refuses")
        editFirstMessage(" Go.")
        saveButton.tap()
        let error = app.staticTexts["elevenlabs.prompt.saveError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5), "no error")
        XCTAssertTrue(error.label.contains("HTTP 403"), error.label)
        XCTAssertTrue(error.label.contains("may not be allowed to write agents"), error.label)
        XCTAssertTrue(app.buttons["elevenlabs.prompt.retry"].exists)
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
    }

    func testAChangeMadeElsewhereIsAConflictWithBothWaysOut() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        saveButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitForExistence(timeout: 5), "no conflict")
        let theirs = app.buttons["elevenlabs.prompt.loadTheirs"]
        XCTAssertTrue(theirs.exists)
        XCTAssertTrue(app.buttons["elevenlabs.prompt.overwrite"].exists)
        theirs.tap()
        XCTAssertTrue((promptText.value as? String ?? "").contains("Changed in the ElevenLabs dashboard."))
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(saveButton.isEnabled)

        editFirstMessage(" Go.")
        saveButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saved"].waitForExistence(timeout: 5), "not saved")
    }

    func testSaveMineAnywayWritesOverTheOtherChange() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        saveButton.tap()
        let overwrite = app.buttons["elevenlabs.prompt.overwrite"]
        XCTAssertTrue(overwrite.waitForExistence(timeout: 5), "no conflict")
        overwrite.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saved"].waitForExistence(timeout: 5), "not saved")
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
    }

    func testWithoutAKeyTheRowSaysSo() {
        launchWithAgentScript("echo", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Agent Prompt row isn't on screen")
        XCTAssertFalse(row.isEnabled, "the row opens without a key")
        XCTAssertTrue(row.label.contains("Needs a key"), row.label)
    }
}
