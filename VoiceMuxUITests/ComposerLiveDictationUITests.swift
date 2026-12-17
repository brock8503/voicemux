import XCTest

/// Dictation's words show in the composer's field as they are heard, after the draft, and Stop leaves them there.
final class ComposerLiveDictationUITests: VoiceMuxUITestCase {
    static let transcript = "and then run the focused tests on the simulator"
    static let hearings = "and|and then|and then run the focus|and then run the focused tests on the"

    func testWordsShowAfterTheDraftAsTheyAreHeard() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = Self.transcript
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARINGS"] = Self.hearings
        launchSeededSimulatorTerminal(attachesTmux: false)

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeTextKeepingFirstKey("Fix the flaky login test")
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let live = app.descendants(matching: .any)["terminal.composer.dictation.live"]
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["terminal.composer.dictation.cancel"].exists, "dictation has only Stop")
        XCTAssertEqual(live.label, "Dictating")
        XCTAssertTrue(waitForLiveValue(live, "Fix the flaky login test and then run the focus"), "no partial")
        attach("partial")
        XCTAssertTrue(waitForLiveValue(live, "Fix the flaky login test " + Self.transcript), "the words didn't show")
        attach("heard")

        stop.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Fix the flaky login test " + Self.transcript)
        XCTAssertFalse(live.exists)
        attach("stopped")
    }

    private func waitForLiveValue(_ element: XCUIElement, _ value: String) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        return XCTWaiter.wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: 5) == .completed
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
