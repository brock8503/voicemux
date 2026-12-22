import XCTest

/// Settings' Agent section has no Save: a switch saves as it is flipped, and leaving Settings over a token endpoint
/// that can't be saved asks first (the user's call of 2026-12-14). A field saving when it is left, and the question
/// after the section scrolls away, are AgentSettingsAutosaveAppTests.
final class AgentSettingsAutosaveUITests: AgentUITestCase {
    private var saved: XCUIElement { app.staticTexts["agent.settings.saved"] }

    private func reach(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let reached = scrollSettings { isTappableInSettings(control) }
            || scrollSettings(back: true) { isClearOfSettingsBar(control) }
        XCTAssertTrue(reached, "\(control) isn't on screen", file: file, line: line)
    }

    private func openSettings() {
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 20), "Settings didn't open")
    }

    /// Home's Settings is pushed: Back closes it.
    private func closeSettings() {
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["library.settings"].waitToExist(timeout: 5), "Settings didn't close")
    }

    func testTheVoiceSwitchSavesAsItIsFlipped() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        openSettings()
        let voice = app.switches["agent.settings.voice"]
        reach(voice)
        let before = voice.value as? String
        voice.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(saved.waitToExist(timeout: 5), "flipping Voice didn't save it")

        closeSettings()
        openSettings()
        reach(voice)
        XCTAssertNotEqual(voice.value as? String, before, "Voice wasn't kept")
    }

    func testLeavingOverAnEndpointThatCantBeSavedAsksFirst() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        openSettings()
        let privateAgent = app.switches["agent.settings.private"]
        reach(privateAgent)
        if (privateAgent.value as? String) != "1" {
            privateAgent.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        let endpoint = app.textFields["agent.settings.token-endpoint"]
        reach(endpoint)
        endpoint.tap()
        endpoint.typeText("http://example.com/token\n")
        XCTAssertTrue(app.staticTexts["Use an https:// address."].waitToExist(timeout: 3), "the endpoint isn't red")

        let back = app.buttons["settings.back"]
        XCTAssertTrue(back.waitToExist(timeout: 3), "Settings has no Back that asks")
        back.tap()
        let keepEditing = app.buttons["settings.keep-editing"].firstMatch
        XCTAssertTrue(keepEditing.waitToExist(timeout: 3), "leaving over the endpoint didn't ask")
        keepEditing.tap()
        XCTAssertTrue(endpoint.waitToExist(timeout: 3), "Keep Editing left Settings")

        back.tap()
        let discard = app.buttons["settings.discard"].firstMatch
        XCTAssertTrue(discard.waitToExist(timeout: 3), "leaving again didn't ask")
        discard.tap()
        XCTAssertTrue(app.buttons["library.settings"].waitToExist(timeout: 5), "Discard didn't leave Settings")

        openSettings()
        reach(privateAgent)
        if (privateAgent.value as? String) == "1" {
            reach(endpoint)
            XCTAssertNotEqual(endpoint.value as? String, "http://example.com/token", "the bad endpoint was saved")
        }
    }
}
