import XCTest

/// The draft stays editable while dictation runs: what the user types is kept, and the words heard next go in
/// after the caret.
final class ComposerEditWhileDictatingUITests: VoiceMuxUITestCase {
    func testTypingWhileDictatingIsKeptAndNewWordsFollowIt() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = "one two three four"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARINGS"] = "one|one two|one two three|one two three four"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARING_MS"] = "2500"
        launchSeededSimulatorTerminal(attachesTmux: false)

        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeTextKeepingFirstKey("Start")
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForValue(field, "Start one"), "the first words didn't show")
        attach("heard")
        field.typeText(" typed")
        // The next words may already be in by the time typing ends, so only the start is checked here.
        XCTAssertTrue(waitForValue(field, "Start one typed", operator: "BEGINSWITH"), "the typing didn't show")
        attach("typed")
        XCTAssertTrue(waitForValue(field, "Start one typed two three four", timeout: 12), "new words didn't follow")
        attach("more heard")

        stop.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Start one typed two three four")
        attach("stopped")
    }

    func testBackspaceWhileDictatingDeletesLiveAndNewWordsFollow() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = "one two three four"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARINGS"] = "one|one two|one two three|one two three four"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARING_MS"] = "4000"
        launchSeededSimulatorTerminal(attachesTmux: false)

        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeTextKeepingFirstKey("Start")
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()

        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForValue(field, "Start one two", timeout: 10), "the first words didn't show")
        attach("heard")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        XCTAssertTrue(waitForValue(field, "Start one", operator: "BEGINSWITH"), "the backspace didn't show")
        XCTAssertFalse((field.value as? String ?? "").contains("two"), "the deleted word came back")
        attach("deleted")
        XCTAssertTrue(waitForValue(field, "Start one three four", timeout: 12), "new words didn't follow")
        attach("more heard")

        stop.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        XCTAssertEqual(field.value as? String, "Start one three four")
        attach("stopped")
    }

    private func waitForValue(
        _ element: XCUIElement, _ value: String, operator comparison: String = "==", timeout: TimeInterval = 5
    ) -> Bool {
        let predicate = NSPredicate(format: "value \(comparison) %@", value)
        let waited = expectation(for: predicate, evaluatedWith: element)
        return XCTWaiter.wait(for: [waited], timeout: timeout) == .completed
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
