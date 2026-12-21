import UIKit
import XCTest
@testable import VoiceMux

/// The draft stays editable while dictation runs: what the user types is kept, and the words heard next go in after
/// the caret (was ComposerEditWhileDictatingUITests). The words come from the simulated dictation backend
/// (`VOICEMUX_DEBUG_DICTATION_*`), one hearing every `hearingMs`. Keys go in only once the composer owns the keyboard
/// (ComposerAppSteps, KeyboardAppProbe.assertOwned), one at a time with a run-loop turn between them, as XCUITest's
/// typeText lets a hearing land between keys.
@MainActor
final class ComposerEditWhileDictatingAppTests: XCTestCase {
    private static let stop = "terminal.composer.dictation.stop"

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            // A failed test must not keep feeding hearings into the next one.
            if AXDriver.find(Self.stop) != nil { TouchDriver.tap(Self.stop) }
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testTypingWhileDictatingIsKeptAndNewWordsFollowIt() {
        startDictating(hearingMs: 2500)
        XCTAssertTrue(waitForText { $0 == "Start one" }, "the first words didn't show: \(text)")
        AppHarness.attachScreenshot("heard", to: self)
        typeKeys(" typed")
        // The next words may already be in by the time typing ends, so only the start is checked here.
        XCTAssertTrue(waitForText { $0.hasPrefix("Start one typed") }, "the typing didn't show: \(text)")
        AppHarness.attachScreenshot("typed", to: self)
        XCTAssertTrue(
            waitForText(timeout: 12) { $0 == "Start one typed two three four" }, "new words didn't follow: \(text)"
        )
        AppHarness.attachScreenshot("more heard", to: self)
        stopDictating()
        XCTAssertEqual(text, "Start one typed two three four")
    }

    func testBackspaceWhileDictatingDeletesLiveAndNewWordsFollow() {
        startDictating(hearingMs: 4000)
        XCTAssertTrue(waitForText(timeout: 10) { $0 == "Start one two" }, "the first words didn't show: \(text)")
        AppHarness.attachScreenshot("heard", to: self)
        deleteKeys(4)
        XCTAssertTrue(waitForText { $0 == "Start one" }, "the backspace didn't show: \(text)")
        XCTAssertFalse(text.contains("two"), "the deleted word came back: \(text)")
        AppHarness.attachScreenshot("deleted", to: self)
        XCTAssertTrue(waitForText(timeout: 12) { $0 == "Start one three four" }, "new words didn't follow: \(text)")
        AppHarness.attachScreenshot("more heard", to: self)
        stopDictating()
        XCTAssertEqual(text, "Start one three four")
    }

    /// Opens the composer on the seeded terminal, types "Start" once it has the keyboard, and touches the microphone,
    /// with "one two three four" heard a word at a time.
    private func startDictating(hearingMs: Int) {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_DEBUG_DICTATION_TRANSCRIPT": "one two three four",
            "VOICEMUX_DEBUG_DICTATION_HEARINGS": "one|one two|one two three|one two three four",
            "VOICEMUX_DEBUG_DICTATION_HEARING_MS": "\(hearingMs)"
        ])
        assertButton("terminal.composer.toggle")
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        // Before dictation no hearing can land between keys: one insert, as the composer's own steps type.
        ComposerAppSteps.type("Start")
        XCTAssertTrue(waitForText { $0 == "Start" }, "the typing didn't show: \(text)")
        assertButton("terminal.composer.mic")
        XCTAssertTrue(TouchDriver.tap("terminal.composer.mic", timeout: 3), "no microphone")
        XCTAssertNotNil(AXDriver.waitFor(Self.stop, timeout: 3), "dictation didn't start")
        assertButton(Self.stop)
    }

    private func stopDictating() {
        XCTAssertTrue(TouchDriver.tap(Self.stop), "no Stop")
        XCTAssertNotNil(AXDriver.waitFor("terminal.composer.mic", timeout: 3), "dictation didn't stop")
        assertButton("terminal.composer.mic")
        AppHarness.attachScreenshot("stopped", to: self)
    }

    /// Each character as a key of its own, once the composer owns the keyboard, with a run-loop turn after it.
    private func typeKeys(_ keys: String) {
        for key in keys {
            ComposerAppSteps.type(String(key))
            AppHarness.spin(timeout: 0.05)
        }
    }

    /// `count` presses of the delete key, each once the composer owns the keyboard, with a run-loop turn after it.
    private func deleteKeys(_ count: Int) {
        for _ in 0..<count {
            KeyboardAppProbe.assertOwned(by: "composer", input: ComposerAppSteps.field)?.deleteBackward()
            AppHarness.spin(timeout: 0.05)
        }
    }

    private func assertButton(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = AXDriver.waitForSettled(key, timeout: 5)
        XCTAssertEqual(element?.accessibilityTraits.contains(.button), true, "\(key) isn't a button",
                       file: file, line: line)
    }

    private var text: String { ComposerAppSteps.text ?? "" }

    private func waitForText(timeout: TimeInterval = 5, _ matches: (String) -> Bool) -> Bool {
        AppHarness.spin(timeout: timeout) { matches(text) }
    }
}
