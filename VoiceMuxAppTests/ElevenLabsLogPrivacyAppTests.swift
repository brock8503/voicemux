import UIKit
import XCTest
@testable import VoiceMux

/// The ElevenLabs key, the agent's prompt and its first message never reach the log ring or the exported logs: each
/// carries a marker, and the app reports how many markers it finds on the Export Logs button (was
/// ElevenLabsLogPrivacyUITests). Detailed logging is on, as the UI test's launch argument set it.
@MainActor
final class ElevenLabsLogPrivacyAppTests: XCTestCase {
    static let markers = [
        "key": "sk_KEYSECRET-2f9b",
        "prompt": "PROMPTSECRET-7d1e",
        "first": "FIRSTSECRET-4c8a"
    ]

    private var previousDeadline: Date?

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AgentAppLaunch.tearDown()
            if let previousDeadline {
                let start = previousDeadline.addingTimeInterval(-VoiceMuxLogSettings.duration)
                VoiceMuxLogSettings.shared.setDetailed(true, now: start)
            } else {
                VoiceMuxLogSettings.shared.setDetailed(false)
            }
        }
    }

    func testTheKeyPromptAndFirstMessageStayOutOfTheExportedLogs() {
        previousDeadline = VoiceMuxLogSettings.shared.detailedUntil
        VoiceMuxLogSettings.shared.setDetailed(true)
        AgentAppLaunch.launch(script: "echo", opensTerminal: false, environment: [
            "VOICEMUX_UI_TESTING_LOG_MARKERS": Self.markers.values.joined(separator: "\n"),
            "VOICEMUX_UI_TEST_ELEVENLABS_AGENT": "refuses"
        ])
        XCTAssertTrue(VoiceMuxLogSettings.shared.isDetailed, "detailed logging is off")
        XCTAssertNotNil(AXDriver.waitFor("library.settings", timeout: 20), "no Settings button")
        tapButton("library.settings", "Settings")
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")

        // The key, typed and kept.
        XCTAssertNotNil(reach("elevenlabs.settings.key"), "the key field isn't on screen")
        let keyField = AXDriver.textInput("elevenlabs.settings.key") as? UITextField
        XCTAssertEqual(keyField?.isSecureTextEntry, true, "the key field isn't a secure field")
        tapAndType(Self.markers["key"]! + "\n", into: "elevenlabs.settings.key")

        // The prompt and first message, edited and saved by leaving with Back, which the stand-in refuses: the
        // failure is logged too.
        let opens = AppHarness.spin(timeout: 5) {
            AXDriver.find("elevenlabs.settings.prompt").map(AXDriver.isEnabled) == true
        }
        XCTAssertTrue(opens, "the row didn't open up once the key was saved")
        XCTAssertNotNil(reach("elevenlabs.settings.prompt"), "the Agent Prompt row isn't on screen")
        tapButton("elevenlabs.settings.prompt", "Agent Prompt")
        XCTAssertNotNil(AXDriver.waitFor("elevenlabs.prompt.text", timeout: 10), "the prompt didn't load")
        XCTAssertTrue(AXDriver.textInput("elevenlabs.prompt.text") is UITextView, "the prompt isn't a text view")
        tapAndType(" " + Self.markers["prompt"]!, into: "elevenlabs.prompt.text")
        // TextField(axis: .vertical) is drawn by a UITextView, which XCUITest lists among app.textFields.
        let firstInput = AXDriver.textInput("elevenlabs.prompt.firstMessage")
        XCTAssertTrue(
            (firstInput as? UITextView)?.isEditable == true,
            "the first message isn't an editable text field"
        )
        tapAndType(" " + Self.markers["first"]!, into: "elevenlabs.prompt.firstMessage")
        tapButton("elevenlabs.prompt.back", "Back")
        let failed = AppHarness.spin(timeout: 5) {
            AXDriver.findAll { $0 == "elevenlabs.prompt.saveError" }
                .contains { $0.accessibilityTraits.contains(.staticText) }
        }
        XCTAssertTrue(failed, "no save error text")
        tapButton("elevenlabs.prompt.revert", "Revert")
        AppHarness.waitForTransitions()
        tapBarBackButton()
        XCTAssertTrue(AXDriver.waitForAbsence("elevenlabs.prompt.text", timeout: 5), "still on the prompt page")

        guard let export = reach("settings.export-logs") else { return XCTFail("Export Logs isn't whole on screen") }
        XCTAssertTrue(export.accessibilityTraits.contains(.button), "Export Logs isn't a button")
        XCTAssertTrue(TouchDriver.tap("settings.export-logs"))
        let counted = AppHarness.spin(timeout: 5) {
            AXDriver.find("settings.export-logs")?.accessibilityValue?.hasSuffix("markers") == true
        }
        XCTAssertTrue(counted, "Export Logs never counted the markers")
        XCTAssertEqual(AXDriver.find("settings.export-logs")?.accessibilityValue, "VoiceMux logs; launch; 0 markers")
    }

    /// A touch on `key` once it has settled, checked to be a button as app.buttons found it.
    private func tapButton(_ key: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard AXDriver.waitForSettled(key, timeout: 5) != nil else {
            return XCTFail("no \(name)", file: file, line: line)
        }
        let isButton = AXDriver.findAll { $0 == key }.contains { $0.accessibilityTraits.contains(.button) }
        XCTAssertTrue(isButton, "\(name) isn't a button", file: file, line: line)
        XCTAssertTrue(TouchDriver.tap(key), "\(name) didn't take the touch", file: file, line: line)
    }

    /// `key`'s element once the form has made it, scrolled whole on screen and settled; nil otherwise.
    private func reach(_ key: String) -> NSObject? {
        guard let element = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(element)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2), let window = AppHarness.root else { return nil }
        let frame = window.convert(settled.accessibilityFrame, from: nil)
        guard frame.minY >= window.bounds.minY, frame.maxY <= window.bounds.maxY - 34,
              AXDriver.isHittable(settled) else { return nil }
        return settled
    }

    /// A finger on the navigation bar's back button, the bar's leading button, as the UI test's first bar button.
    private func tapBarBackButton() {
        var controller = AppHarness.root?.rootViewController
        while let next = controller?.presentedViewController, !next.isBeingDismissed { controller = next }
        func bars(in view: UIView) -> [UINavigationBar] {
            ((view as? UINavigationBar).map { [$0] } ?? []) + view.subviews.flatMap(bars)
        }
        guard let bar = controller.flatMap({ bars(in: $0.view) })?.first(where: { !$0.isHidden && $0.window != nil })
        else { return XCTFail("no navigation bar") }
        let barFrame = bar.convert(bar.bounds, to: nil)
        let back = AXDriver.findAllByLabel { _ in true }.filter {
            $0.accessibilityTraits.contains(.button) && barFrame.contains($0.accessibilityFrame)
                && $0.accessibilityFrame.midX < barFrame.midX
        }.min { $0.accessibilityFrame.minX < $1.accessibilityFrame.minX }
        guard let back, AXDriver.isHittable(back) else { return XCTFail("no back button on the bar") }
        let frame = back.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A touch on `key`'s field, then `text` a key at a time with a run-loop turn after each, once the touch has given
    /// the field the keyboard: it must be the first responder with the keyboard up, and nothing forces the focus.
    /// The text goes in where the touch left the caret, as XCUITest's tap and typeText do.
    private func tapAndType(_ text: String, into key: String) {
        XCTAssertTrue(TouchDriver.tap(key), "no \(key)")
        var input: (UIView & UITextInput)?
        let owned = AppHarness.spin(timeout: 3) {
            input = AXDriver.textInput(key)
            return KeyboardAppProbe.isUp && input?.isFirstResponder == true
        }
        guard owned, let input else { return XCTFail("\(key) didn't take the keyboard") }
        for character in text {
            if character == "\n", let field = input as? UITextField {
                XCTAssertTrue(field.text == String(text.dropLast()), "the key marker wasn't typed")
            }
            input.insertText(String(character))
            AppHarness.spin(timeout: 0.05)
        }
        if let editor = input as? UITextView {
            XCTAssertTrue(editor.text.contains(text), "the marker didn't reach \(key)")
        }
    }
}
