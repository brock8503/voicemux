import UIKit
import XCTest
@testable import VoiceMux

/// The terminal composer's steps in process, as the UI tests take them: open it from the toolbar, focus its field
/// (its keyboard comes up), type, and close it from its grabber. Each is a real touch.
@MainActor
enum ComposerAppSteps {
    static let field = "terminal.composer.field"

    /// Opens the composer from the toolbar's toggle, which leaves the keyboard as it was.
    static func open(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap("terminal.composer.toggle"), file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor(field, timeout: 5), "the composer didn't open", file: file, line: line)
        XCTAssertTrue(AXDriver.textInput(field) is UITextView, "the composer's field isn't a text view",
                      file: file, line: line)
        AppHarness.waitForTransitions()
    }

    /// Taps the composer's field and waits for its keyboard.
    static func focus(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap(field), file: file, line: line)
        XCTAssertTrue(KeyboardAppProbe.waitForUp(timeout: 8), "the composer took no keyboard", file: file, line: line)
    }

    /// Types `text` into the focused composer, as the keyboard does, once its field (a text view) is the first
    /// responder and the composer owns the keyboard; it doesn't focus the field itself, so a composer that never took
    /// the keys fails here.
    static func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let input = KeyboardAppProbe.assertOwned(by: "composer", input: field, file: file, line: line) else {
            return
        }
        XCTAssertTrue(input is UITextView, "the composer's field isn't a text view: \(Swift.type(of: input))",
                      file: file, line: line)
        input.selectedTextRange = input.textRange(from: input.endOfDocument, to: input.endOfDocument)
        input.insertText(text)
        AppHarness.spin(timeout: 0.1)
    }

    static var text: String? {
        AXDriver.textInput(field).flatMap { input in
            input.textRange(from: input.beginningOfDocument, to: input.endOfDocument).flatMap(input.text(in:))
        }
    }

    /// A press and a 60 pt drag down from the centre of the composer's grabber.
    static func dragGrabber(file: StaticString = #filePath, line: UInt = #line) {
        guard let grabber = AXDriver.waitForSettled("terminal.composer.keyboard-dismiss", timeout: 3)?
            .accessibilityFrame else { return XCTFail("no composer grabber", file: file, line: line) }
        let start = CGPoint(x: grabber.midX, y: grabber.midY)
        FingerAppDriver.drag(from: start, to: CGPoint(x: start.x, y: start.y + 60), press: 0.05, duration: 0.2)
        AppHarness.spin(timeout: 0.5)
    }

    /// Closes the composer from its grabber: drags hide the keyboard when it is up (up to three), the next closes.
    static func close(file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 where KeyboardAppProbe.isUp {
            dragGrabber(file: file, line: line)
            KeyboardAppProbe.waitForUp(false, timeout: 3)
        }
        XCTAssertFalse(KeyboardAppProbe.isUp, "three grabber drags did not hide the keyboard", file: file, line: line)
        dragGrabber(file: file, line: line)
        XCTAssertTrue(AXDriver.waitForAbsence(field, timeout: 3), "the composer didn't close", file: file, line: line)
    }
}
