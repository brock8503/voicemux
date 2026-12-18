import XCTest

/// Dictation keeps the composer's idle layout: the + stays, Stop is the microphone in the accent where the
/// microphone was, and no "Dictating" label shows. The field grows with what is heard up to the typed text's six
/// lines, then shows the newest words; Stop leaves the text at the height it grew to. Each test attaches its
/// numbers and a still.
final class ComposerDictationKeepsLayoutUITests: VoiceMuxUITestCase {
    private static let sentence = """
    Okay so here is what I want to try next. Open the release notes from yesterday and read me the part about the \
    composer changes, then compare it with what actually landed on main this morning. If anything is missing, \
    write it down as a short list with one line for each change and the commit it came from. After that run the \
    focused composer tests on the simulator, and when they pass, put the stills next to the old ones so I can see \
    the difference side by side on my phone tonight. Keep it short and do not send anything to review until I \
    have looked at the clip myself.
    """

    func testWithTheKeyboardDownTheFieldGrowsWithTheWordsAndStopKeepsItsHeight() {
        let heights = dictate(keyboardUp: false)
        XCTAssertGreaterThan(heights.live, 3 * 36, "the field didn't grow with the words")
        XCTAssertGreaterThanOrEqual(heights.afterStop, heights.live - 2, "Stop shrank the text")
    }

    func testWithTheKeyboardUpTheFieldGrowsWithTheWordsAndStopKeepsItsHeight() {
        let heights = dictate(keyboardUp: true)
        XCTAssertGreaterThan(heights.live, 3 * 36, "the field didn't grow with the words")
        XCTAssertGreaterThanOrEqual(heights.afterStop, heights.live - 2, "Stop shrank the text")
    }

    private func dictate(keyboardUp: Bool) -> (live: CGFloat, afterStop: CGFloat) {
        let words = Self.sentence.split(separator: " ")
        let hearings = (1..<words.count).map { words.prefix($0).joined(separator: " ") }
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"] = words.joined(separator: " ")
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARINGS"] = hearings.joined(separator: "|")
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_HEARING_MS"] = "200"
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_LEVELS"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        launchSeededSimulatorTerminal(attachesTmux: false)
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        continuePastKeyboardTutorial()
        field.typeTextKeepingFirstKey("Let's go.")
        if !keyboardUp {
            // The grabber's first drag down hides the keyboard and leaves the composer open.
            dragComposerGrabber()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard stayed up")
        }
        app.buttons["terminal.composer.mic"].tap()

        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["terminal.composer.attachments"].exists, "dictation hid the +")
        XCTAssertFalse(app.descendants(matching: .any)["terminal.composer.dictation.status"].exists)
        let live = app.descendants(matching: .any)["terminal.composer.dictation.live"]
        let heard = NSPredicate(format: "value == %@", "Let's go. " + words.joined(separator: " "))
        let wait = Double(words.count) * 0.2 + 5
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: heard, evaluatedWith: live)], timeout: wait), .completed)
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let bar = app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch
        let screen = app.windows.firstMatch.frame
        let keyboard = keyboardUp ? app.keyboards.firstMatch.frame : .zero
        let liveHeight = live.frame.height
        attach(
            keyboardUp ? "keyboard-up" : "keyboard-down",
            numbers: "screen \(screen.size) keyboard \(keyboard.height) composer \(bar.frame) live \(liveHeight)"
        )

        stop.tap()
        XCTAssertTrue(app.buttons["terminal.composer.mic"].waitForExistence(timeout: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach(keyboardUp ? "keyboard-up-stopped" : "keyboard-down-stopped", numbers: "field \(field.frame)")
        return (liveHeight, field.frame.height)
    }

    private func attach(_ name: String, numbers: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        let text = XCTAttachment(string: numbers)
        text.name = name + "-numbers"
        text.lifetime = .keepAlways
        add(text)
    }
}
