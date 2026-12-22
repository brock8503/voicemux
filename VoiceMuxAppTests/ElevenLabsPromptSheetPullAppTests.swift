import UIKit
import XCTest
@testable import VoiceMux

/// Pulling the Settings sheet with an edited Agent Prompt stays on a save conflict. A second pull asks before
/// discarding. The successful save and pulls after leaving the editor stay in ElevenLabsPromptSheetPullUITests.
@MainActor
final class ElevenLabsPromptSheetPullAppTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testPullingSettingsDownDuringAConflictStaysThenAsks() {
        openEditedFromTerminal()
        pullSheetDown()
        assertConflictShown()
        XCTAssertTrue(AXDriver.textInput("elevenlabs.prompt.text") is UITextView, "Settings closed on a conflict")
        pullSheetDown()
        guard let alert = AXDriver.alert(timeout: 3) else { return XCTFail("a pull during a conflict didn't ask") }
        XCTAssertEqual(alert.title, "Your Edit Isn't Saved")
        assertButton("elevenlabs.prompt.leave.discard")
        XCTAssertTrue(AXDriver.tapAlertAction("Discard"), "Discard didn't take the touch")
        XCTAssertTrue(AXDriver.waitForAbsence("settings.form", timeout: 5), "Settings didn't close after Discard")
    }

    private func assertButton(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        let found = AppHarness.spin(timeout: 3) {
            AXDriver.findAll { $0 == key }.contains { $0.accessibilityTraits.contains(.button) }
        }
        XCTAssertTrue(found, "no button for \(key)", file: file, line: line)
    }

    /// The conflict's words, as text: the old test found them among app.staticTexts.
    private func assertConflictShown(file: StaticString = #filePath, line: UInt = #line) {
        let shown = AppHarness.spin(timeout: 5) {
            AXDriver.findAll { $0 == "elevenlabs.prompt.conflict" }
                .contains { $0.accessibilityTraits.contains(.staticText) }
        }
        XCTAssertTrue(shown, "no conflict text", file: file, line: line)
    }

    /// Settings over the terminal with a saved key, the prompt page open, and " Go." typed at the first message's end.
    private func openEditedFromTerminal() {
        AgentAppLaunch.launch(script: "echo", environment: [
            "VOICEMUX_UI_TEST_ELEVENLABS_KEY": "saved", "VOICEMUX_UI_TEST_ELEVENLABS_AGENT": "conflict"
        ])
        XCTAssertNotNil(AXDriver.waitFor("terminal.navigation", timeout: 20), "no terminal navigation")
        assertButton("terminal.navigation")
        XCTAssertTrue(TouchDriver.tap("terminal.navigation"))
        while AXDriver.waitForSettled("terminal.navigation.back", timeout: 1) != nil {
            assertButton("terminal.navigation.back")
            guard TouchDriver.tap("terminal.navigation.back") else { return XCTFail("Back didn't take the touch") }
        }
        assertButton("terminal.navigation.settings")
        XCTAssertTrue(TouchDriver.tap("terminal.navigation.settings", timeout: 2), "no Settings on the servers")
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")
        guard let row = AXDriver.scroll("settings.form", untilFinds: "elevenlabs.settings.prompt") else {
            return XCTFail("the Agent Prompt row isn't on screen")
        }
        AXDriver.scrollToVisible(row)
        assertButton("elevenlabs.settings.prompt")
        guard let settled = AXDriver.waitForSettled("elevenlabs.settings.prompt", timeout: 2),
              let window = AppHarness.root else { return XCTFail("no Agent Prompt row") }
        let frame = window.convert(settled.accessibilityFrame, from: nil)
        XCTAssertGreaterThanOrEqual(frame.minY, window.bounds.minY)
        XCTAssertLessThanOrEqual(frame.maxY, window.bounds.maxY - 34)
        XCTAssertTrue(AXDriver.isHittable(settled))
        XCTAssertTrue(TouchDriver.tap("elevenlabs.settings.prompt"), "no Agent Prompt row")
        XCTAssertNotNil(AXDriver.waitFor("elevenlabs.prompt.text", timeout: 10), "the prompt didn't load")
        XCTAssertTrue(AXDriver.textInput("elevenlabs.prompt.text") is UITextView, "the prompt isn't a text view")

        guard let first = AXDriver.waitForSettled("elevenlabs.prompt.firstMessage", timeout: 5) else {
            return XCTFail("no first message field")
        }
        // TextField(axis: .vertical) is drawn by a UITextView, which XCUITest lists among app.textFields.
        let input = AXDriver.textInput("elevenlabs.prompt.firstMessage")
        XCTAssertTrue(
            (input as? UITextView)?.isEditable == true, "not an editable text field"
        )
        let field = first.accessibilityFrame
        let end = CGPoint(x: field.minX + field.width * 0.97, y: field.midY)
        tapAndType(" Go.", into: "elevenlabs.prompt.firstMessage", at: end)
    }

    /// Pulls the sheet down by its navigation bar, from its middle to near the screen's foot, as a finger does.
    private func pullSheetDown() {
        AppHarness.waitForTransitions()
        guard let window = AppHarness.root, let bar = sheetNavigationBar() else { return XCTFail("no sheet bar") }
        // Once the bar has held still for two looks 0.1 s apart: a sheet sliding in has part of its way.
        var last = CGRect.null
        var frame = CGRect.null
        let settled = AppHarness.spin(timeout: 3) {
            frame = bar.convert(bar.bounds, to: nil)
            defer { last = frame }
            AppHarness.spin(timeout: 0.1)
            return frame == last
        }
        XCTAssertTrue(settled, "the sheet's bar never held still")
        TouchDriver.drag(
            from: CGPoint(x: frame.midX, y: frame.midY), to: CGPoint(x: frame.midX, y: window.bounds.height * 0.95),
            hold: 0.1, steps: 20, stepDelay: 0.016
        )
        AppHarness.spin(timeout: 0.5)
        AppHarness.waitForTransitions()
    }

    /// The navigation bar of the topmost sheet presented over the app's window.
    private func sheetNavigationBar() -> UINavigationBar? {
        var controller = AppHarness.root?.rootViewController
        while let next = controller?.presentedViewController, !next.isBeingDismissed { controller = next }
        func bars(in view: UIView) -> [UINavigationBar] {
            let own = (view as? UINavigationBar).map { [$0] } ?? []
            return own + view.subviews.flatMap(bars)
        }
        return controller.flatMap { bars(in: $0.view) }?.first { !$0.isHidden && $0.window != nil && $0.alpha > 0 }
    }

    /// A touch on `key`'s field, then `text` a key at a time with a run-loop turn after each, once the touch has given
    /// the field the keyboard: it must be the first responder with the keyboard up, and nothing forces the focus.
    /// The text goes in where the touch left the caret, as XCUITest's tap and typeText do.
    private func tapAndType(_ text: String, into key: String, at point: CGPoint? = nil) {
        if let point { TouchDriver.tap(at: point) } else { XCTAssertTrue(TouchDriver.tap(key), "no \(key)") }
        var input: (UIView & UITextInput)?
        let owned = AppHarness.spin(timeout: 3) {
            input = AXDriver.textInput(key)
            return KeyboardAppProbe.isUp && input?.isFirstResponder == true
        }
        guard owned, let input else { return XCTFail("\(key) didn't take the keyboard") }
        for character in text {
            input.insertText(String(character))
            AppHarness.spin(timeout: 0.05)
        }
    }
}
