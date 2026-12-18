import XCTest

/// The dictating microphone's fill through a quiet room, a voice at arm's length and a loud voice, for the clip and
/// stills: the room stays empty, the voice fills it, and the loud voice doesn't pin it full.
final class ComposerMicLevelRoomUITests: VoiceMuxUITestCase {
    func testTheMicrophoneFillsWithAVoiceAndNotWithTheRoom() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = "hello"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARING_MS"] = "60000"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_LEVELS"] = "room"
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        launchSeededSimulatorTerminal(attachesTmux: false)
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))

        // The room's phases from the debug backend: 3 s quiet, 6 s speech, 5 s loud.
        for (name, seconds) in [("quiet room", 2.5), ("speech", 4.0), ("loud", 4.5), ("loud later", 2.0)] {
            pause(seconds)
            attach(name)
        }
        stop.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
    }

    private func pause(_ seconds: TimeInterval) {
        let never = expectation(description: "a pause")
        _ = XCTWaiter.wait(for: [never], timeout: seconds)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
