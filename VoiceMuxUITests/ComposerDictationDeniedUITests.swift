import XCTest

/// Dictation with the microphone off says so in a toast whose button opens Settings.
final class ComposerDictationDeniedUITests: VoiceMuxUITestCase {
    func testMicrophoneDeniedToastOffersOpenSettings() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_MIC_DENIED"] = "1"
        launchSeededSimulatorTerminal(attachesTmux: false)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let text = app.staticTexts["toast.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "microphone denied toast"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertTrue(text.label.contains("Allow microphone access in Settings"), "toast: \(text.label)")
        XCTAssertEqual(app.buttons["toast.action"].label, "Open Settings")
    }
}
