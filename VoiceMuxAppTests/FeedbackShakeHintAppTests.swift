import UIKit
import XCTest
@testable import VoiceMux

/// One shake over the composer only says a second one reports a problem (was FeedbackReportUITests'
/// testASingleShakeShowsTheHintAndOpensNothing). The shake goes through the key window's own motionEnded, as the
/// app's DEBUG shake hook and a real shake do.
@MainActor
final class FeedbackShakeHintAppTests: XCTestCase {
    /// When the shake went in, so tearDown can outlast its window.
    private var shakeTime: TimeInterval?

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            settleShakeState()
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testASingleShakeShowsTheHintAndOpensNothing() {
        AppHarness.launchSeededSimulatorTerminal(["VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}"])
        let toggle = AXDriver.waitForSettled("terminal.composer.toggle", timeout: 10)
        guard let toggle else { return XCTFail("the composer toggle is missing") }
        XCTAssertTrue(toggle.accessibilityTraits.contains(.button), "the composer toggle isn't a button")
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        XCTAssertNotNil(holdsKeyboard(), "no keyboard before the shake")

        guard let window = AppHarness.root else { return XCTFail("no window") }
        XCTAssertTrue(window.isKeyWindow, "the app's window isn't key")
        shakeTime = ProcessInfo.processInfo.systemUptime
        window.motionEnded(.motionShake, with: nil)

        guard let hint = AXDriver.waitFor("feedback.shakeHint", timeout: 2) else {
            return XCTFail("no hint after one shake")
        }
        AppHarness.attachScreenshot("feedback-shake-hint", to: self)
        XCTAssertTrue(hint is UILabel, "the hint isn't a label: \(type(of: hint))")
        XCTAssertEqual(hint.accessibilityLabel, "Shake again to report a problem")
        XCTAssertNil(AXDriver.find("feedback.sheet"), "one shake opened the report")
        assertKeyboardHeldNow("the hint put the keyboard away")
        XCTAssertTrue(AXDriver.waitForAbsence("feedback.shakeHint", timeout: 5), "the hint stayed up")
        XCTAssertNil(AXDriver.find("feedback.sheet"), "the report opened after the hint")
    }

    /// The composer's field while the keyboard is up and the composer owns it, within assertOwned's 3 s.
    private func holdsKeyboard(file: StaticString = #filePath, line: UInt = #line) -> (UIView & UITextInput)? {
        KeyboardAppProbe.assertOwned(by: "composer", input: ComposerAppSteps.field, file: file, line: line)
    }

    /// One read, no polling, as XCUITest's single app.keyboards.exists was: the keyboard is up, the composer's field
    /// is the first responder and the composer owns the keyboard at this moment. A hint that drops the keyboard and
    /// gets it back fails here.
    private func assertKeyboardHeldNow(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let keyboardUp = KeyboardAppProbe.isUp
        let first = AXDriver.textInput(ComposerAppSteps.field)?.isFirstResponder == true
        let owner = parseProbePairs(AXDriver.find("terminal.keyboard.continuity")?.accessibilityValue ?? "")["owner"]
        XCTAssertTrue(
            keyboardUp && first && owner == "composer",
            "\(message): keyboard up \(keyboardUp), first responder \(first), owner \(owner ?? "none")",
            file: file, line: line
        )
    }

    /// FeedbackReporter keeps its shake gesture and hint in statics the test can't reach. A hint's end resets the
    /// gesture, and a first shake older than FeedbackShakeGesture.window can't pair with the next one, so waiting out
    /// both leaves no first shake for the next test, even when this one failed between the shake and the hint.
    private func settleShakeState() {
        guard let shakeTime else { return }
        let settled = AppHarness.spin(timeout: FeedbackShakeGesture.window + 5) {
            ProcessInfo.processInfo.systemUptime - shakeTime > FeedbackShakeGesture.window + 0.2
                && AXDriver.find("feedback.shakeHint") == nil
        }
        XCTAssertTrue(settled, "the shake hint never went, so its first shake may still be held")
        self.shakeTime = nil
    }
}
