import XCTest

/// Settings' Agent Prompt page, against a stand-in ElevenLabs agent (`VOICEMUX_UI_TEST_ELEVENLABS_AGENT`).
final class ElevenLabsPromptEditorUITests: AgentUITestCase {
    private func openEditor(agent: String = "ok") {
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_KEY"] = "saved"
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_AGENT"] = agent
        launchWithAgentScript("echo", opensTerminal: false)
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 20), "Settings didn't open")
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Agent Prompt row isn't on screen")
        row.tap()
        XCTAssertTrue(promptText.waitToExist(timeout: 10), "the prompt didn't load")
    }

    private var promptText: XCUIElement { app.textViews["elevenlabs.prompt.text"] }
    private var firstMessage: XCUIElement { app.textFields["elevenlabs.prompt.firstMessage"] }
    private var backButton: XCUIElement { app.buttons["elevenlabs.prompt.back"] }
    private var promptRow: XCUIElement { app.buttons["elevenlabs.settings.prompt"] }

    /// Types `text` at the end of the first message: a tap on its trailing edge puts the cursor there.
    private func editFirstMessage(_ text: String) {
        firstMessage.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        firstMessage.typeText(text)
    }

    /// Back to Settings, then the page again: what the agent holds now.
    private func reopen() {
        XCTAssertTrue(promptRow.waitToExist(timeout: 10), "the page didn't close")
        XCTAssertTrue(promptText.waitForNonExistence(timeout: 5), "the page is still there")
        promptRow.tap()
        XCTAssertTrue(promptText.waitToExist(timeout: 10), "the prompt didn't load")
    }

    func testAnEditIsSavedAsThePageIsLeftAndRevertTakesItBack() {
        openEditor()
        XCTAssertTrue((promptText.value as? String ?? "").contains("You are the voice of VoiceMux"))
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(app.buttons["elevenlabs.prompt.save"].exists, "there is still a Save button")
        XCTAssertFalse(backButton.exists, "the saving Back shows with nothing edited")
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.alsoSent"].exists, "no Also Sent by VoiceMux")

        editFirstMessage(" Go.")
        let revert = app.buttons["elevenlabs.prompt.revert"]
        XCTAssertTrue(revert.exists, "no Revert while edited")
        XCTAssertTrue(backButton.exists, "no Back while edited")
        revert.tap()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(revert.exists)
        XCTAssertFalse(backButton.exists)

        editFirstMessage(" Go.")
        backButton.tap()
        reopen()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.", "Back didn't save")
    }

    func testASlowSaveShowsSavingAndLocksTheFieldsThenLeaves() {
        openEditor(agent: "slow")
        editFirstMessage(" Go.")
        backButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.savingNote"].waitToExist(timeout: 3), "no Saving note")
        XCTAssertTrue(app.activityIndicators["elevenlabs.prompt.saving"].exists, "no spinner in Back's place")
        XCTAssertFalse(app.buttons["elevenlabs.prompt.revert"].isEnabled)
        XCTAssertTrue(promptRow.waitToExist(timeout: 10), "the page didn't close once saved")
    }

    func testARefusedSaveStaysSaysWhyAndCanLeaveWithoutSaving() {
        openEditor(agent: "refuses")
        editFirstMessage(" Go.")
        backButton.tap()
        let error = app.staticTexts["elevenlabs.prompt.saveError"]
        XCTAssertTrue(error.waitToExist(timeout: 5), "no error")
        XCTAssertTrue(error.label.contains("HTTP 403"), error.label)
        XCTAssertTrue(error.label.contains("may not be allowed to write agents"), error.label)
        XCTAssertTrue(app.buttons["elevenlabs.prompt.retry"].exists)
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
        app.buttons["elevenlabs.prompt.leaveWithoutSaving"].tap()
        reopen()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
    }

    func testAChangeMadeElsewhereIsAConflictWithBothWaysOut() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        backButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitToExist(timeout: 5), "no conflict")
        XCTAssertTrue(promptText.exists, "the page closed on a conflict")
        let theirs = app.buttons["elevenlabs.prompt.loadTheirs"]
        XCTAssertTrue(theirs.exists)
        XCTAssertTrue(app.buttons["elevenlabs.prompt.overwrite"].exists)
        theirs.tap()
        XCTAssertTrue((promptText.value as? String ?? "").contains("Changed in the ElevenLabs dashboard."))
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?")
        XCTAssertFalse(backButton.exists, "the saving Back shows with nothing edited")

        editFirstMessage(" Go.")
        backButton.tap()
        reopen()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
    }

    func testSaveMineAnywayWritesOverTheOtherChange() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        backButton.tap()
        let overwrite = app.buttons["elevenlabs.prompt.overwrite"]
        XCTAssertTrue(overwrite.waitToExist(timeout: 5), "no conflict")
        overwrite.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saved"].waitToExist(timeout: 5), "not saved")
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.")
    }

    func testBackDuringAConflictAsksAndDiscardLeaves() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        backButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitToExist(timeout: 5), "no conflict")
        backButton.tap()
        let keepEditing = app.buttons["elevenlabs.prompt.leave.keepEditing"].firstMatch
        XCTAssertTrue(keepEditing.waitToExist(timeout: 3), "Back during a conflict didn't ask")
        keepEditing.tap()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.", "Keep Editing lost the edit")
        backButton.tap()
        let discard = app.buttons["elevenlabs.prompt.leave.discard"].firstMatch
        XCTAssertTrue(discard.waitToExist(timeout: 3), "Back during a conflict didn't ask again")
        discard.tap()
        reopen()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session?", "Discard saved the edit")
    }

    func testBackDuringAConflictCanSaveMineAnywayAndLeave() {
        openEditor(agent: "conflict")
        editFirstMessage(" Go.")
        backButton.tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.conflict"].waitToExist(timeout: 5), "no conflict")
        backButton.tap()
        let overwrite = app.buttons["elevenlabs.prompt.leave.overwrite"].firstMatch
        XCTAssertTrue(overwrite.waitToExist(timeout: 3), "Back during a conflict didn't ask")
        overwrite.tap()
        reopen()
        XCTAssertEqual(firstMessage.value as? String, "Ready. Which session? Go.", "Save Mine Anyway didn't save")
    }

    func testWithoutAKeyTheRowSaysSo() {
        launchWithAgentScript("echo", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 20), "Settings didn't open")
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Agent Prompt row isn't on screen")
        XCTAssertFalse(row.isEnabled, "the row opens without a key")
        XCTAssertTrue(row.label.contains("Needs a key"), row.label)
    }
}
