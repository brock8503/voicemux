import XCTest

/// Settings' ElevenLabs section: the API key kept, shown as saved, and forgotten after a confirmation.
final class ElevenLabsSettingsUITests: AgentUITestCase {
    private func openSettings(key: String? = nil) {
        if let key { app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_KEY"] = key }
        launchWithAgentScript("echo", opensTerminal: false)
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 20), "Settings didn't open")
    }

    private func reveal(_ element: XCUIElement, _ what: String) {
        XCTAssertTrue(scrollSettings { isTappableInSettings(element) }, "\(what) isn't on screen")
    }

    func testAKeySavedShowsAsSavedAndRemoveKeyForgetsIt() {
        openSettings()
        let field = app.secureTextFields["elevenlabs.settings.key"]
        reveal(field, "the key field")
        XCTAssertFalse(app.buttons["elevenlabs.settings.key.save"].exists, "the section still has Save Key")
        field.tap()
        field.typeText("sk_typed_key\n")

        let saved = app.descendants(matching: .any)["elevenlabs.settings.key.saved"]
        XCTAssertTrue(saved.waitToExist(timeout: 5), "the key isn't shown as saved")
        XCTAssertTrue(saved.label.contains("Saved on this iPhone"), saved.label)
        let shownKey = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'sk_typed_key'")).firstMatch
        XCTAssertFalse(shownKey.exists, "the key is shown")

        let remove = app.buttons["elevenlabs.settings.key.remove"]
        reveal(remove, "Remove Key")
        remove.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove Key'"))
            .matching(NSPredicate(format: "identifier != 'elevenlabs.settings.key.remove'")).firstMatch
        XCTAssertTrue(confirm.waitToExist(timeout: 5), "no confirmation")
        XCTAssertTrue(app.staticTexts["Remove the API key?"].exists)
        confirm.tap()
        XCTAssertTrue(field.waitToExist(timeout: 5), "the key field isn't back")
        XCTAssertFalse(saved.exists)
    }

    /// A key typed and left without Return is kept too, as Settings closes.
    func testAKeyTypedIsKeptWhenSettingsCloses() {
        openSettings()
        let field = app.secureTextFields["elevenlabs.settings.key"]
        reveal(field, "the key field")
        field.tap()
        field.typeText("sk_typed_key")
        app.navigationBars.buttons.firstMatch.tap()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 5), "Settings didn't close")
        settings.tap()
        let saved = app.descendants(matching: .any)["elevenlabs.settings.key.saved"]
        XCTAssertTrue(scrollSettings { saved.exists }, "the key typed wasn't kept")
    }

    func testCancellingTheConfirmationKeepsTheKey() {
        openSettings(key: "saved")
        let remove = app.buttons["elevenlabs.settings.key.remove"]
        reveal(remove, "Remove Key")
        remove.tap()
        XCTAssertTrue(app.staticTexts["Remove the API key?"].waitToExist(timeout: 5), "no confirmation")
        // iOS 26 shows the confirmation as a popover without Cancel: a tap outside it cancels.
        let cancel = app.buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
        XCTAssertTrue(app.staticTexts["Remove the API key?"].waitForNonExistence(timeout: 5), "still confirming")
        XCTAssertTrue(app.descendants(matching: .any)["elevenlabs.settings.key.saved"].waitToExist(timeout: 5))
        XCTAssertFalse(app.secureTextFields["elevenlabs.settings.key"].exists)
    }

    func testSettingsNoLongerSaysTheKeyStaysOnTheServer() {
        openSettings()
        let field = app.secureTextFields["elevenlabs.settings.key"]
        reveal(field, "the key field")
        let claim = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'stays on your server'")).firstMatch
        XCTAssertFalse(claim.exists, "Settings still says the key stays on the server")
    }
}
