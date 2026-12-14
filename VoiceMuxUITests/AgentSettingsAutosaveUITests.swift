import XCTest

/// Settings' Agent section has no Save: a field saves when it is left, a switch as it is flipped, and leaving
/// Settings over a token endpoint that can't be saved asks first (the user's call of 2026-12-14).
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

    func testAFieldSavesWhenItIsLeft() {
        launchWithAgentScript("live-on-start", opensTerminal: false)
        openSettings()
        let host = app.textFields["agent.settings.host-server-name"]
        reach(host)
        XCTAssertFalse(app.buttons["agent.settings.save"].exists, "the Agent section still has Save")
        host.tap()
        host.typeText("studio\n")
        XCTAssertTrue(saved.waitToExist(timeout: 5), "leaving the field didn't save it")

        closeSettings()
        openSettings()
        reach(host)
        XCTAssertEqual(host.value as? String, "studio", "the host server name wasn't kept")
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

    /// The question isn't stale once the section scrolls away: the bad endpoint is still typed in, so leaving still
    /// asks, and it is there on the way back (voice-dd's review of 2026-12-14).
    func testLeavingAsksAfterTheSectionScrollsAway() {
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

        for _ in 0..<8 where endpoint.isHittable { settingsForm.swipeUp() }
        XCTAssertFalse(endpoint.isHittable, "the Agent section didn't scroll away")
        app.buttons["settings.back"].tap()
        let keepEditing = app.buttons["settings.keep-editing"].firstMatch
        XCTAssertTrue(keepEditing.waitToExist(timeout: 3), "leaving after scrolling away didn't ask")
        keepEditing.tap()
        reach(endpoint)
        XCTAssertEqual(endpoint.value as? String, "http://example.com/token", "the typed endpoint was lost")
    }
}
