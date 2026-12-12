import XCTest

/// The ElevenLabs key, the agent's prompt and its first message never reach the log ring or the exported logs:
/// each carries a marker, and the app reports how many markers it finds on the Export Logs button.
final class ElevenLabsLogPrivacyUITests: AgentUITestCase {
    static let markers = [
        "key": "sk_KEYSECRET-2f9b",
        "prompt": "PROMPTSECRET-7d1e",
        "first": "FIRSTSECRET-4c8a"
    ]

    func testTheKeyPromptAndFirstMessageStayOutOfTheExportedLogs() {
        app.launchArguments += ["-VoiceMuxLog.detailedLoggingUntil", "<date>2099-01-01T00:00:00Z</date>"]
        app.launchEnvironment["VOICEMUX_UI_TESTING_LOG_MARKERS"] = Self.markers.values.joined(separator: "\n")
        app.launchEnvironment["VOICEMUX_UI_TEST_ELEVENLABS_AGENT"] = "refuses"
        launchWithAgentScript("echo", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")

        // The key, typed and kept.
        let keyField = app.secureTextFields["elevenlabs.settings.key"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(keyField) }, "the key field isn't on screen")
        keyField.tap()
        keyField.typeText(Self.markers["key"]!)
        app.buttons["elevenlabs.settings.key.save"].tap()

        // The prompt and first message, edited and saved, which the stand-in refuses: the failure is logged too.
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Agent Prompt row isn't on screen")
        XCTAssertTrue(row.waitForEnabled(timeout: 5), "the row didn't open up once the key was saved")
        row.tap()
        let prompt = app.textViews["elevenlabs.prompt.text"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "the prompt didn't load")
        prompt.tap()
        prompt.typeText(" " + Self.markers["prompt"]!)
        let first = app.textFields["elevenlabs.prompt.firstMessage"]
        first.tap()
        first.typeText(" " + Self.markers["first"]!)
        app.buttons["elevenlabs.prompt.save"].tap()
        XCTAssertTrue(app.staticTexts["elevenlabs.prompt.saveError"].waitForExistence(timeout: 5), "no error")
        app.buttons["elevenlabs.prompt.revert"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let export = app.buttons["settings.export-logs"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(export) }, "Export Logs isn't whole on screen")
        export.tap()
        XCTAssertEqual(export.value as? String, "VoiceMux logs; launch; 0 markers")
    }
}

private extension XCUIElement {
    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
