import UIKit
import XCTest
@testable import VoiceMux

/// Pulling Edit Session down saves the rename without asking. The X journey stays in EditFormsSaveOnCloseUITests.
@MainActor
final class EditSessionPullAppTests: XCTestCase {
    private let row = "library.session.resume"
    private let fieldKey = "connection.session"

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "keyboard still up at teardown")
            AppHarness.tearDown()
        }
    }

    func testEditSessionSavesARenameWhenPulledDown() throws {
        // Home lists the saved session only while the simulated server lists its new name too.
        AppHarness.launch([
            "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
            "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
            "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
            "VOICEMUX_DEBUG_SERVER_PASSWORD": "password",
            "VOICEMUX_UI_TEST_EXTRA_TMUX_SESSIONS": "base-renamed"
        ])
        guard try openAndRename(), try pullFromBar() else { return }
        XCTAssertTrue(AXDriver.waitForAbsence(fieldKey, timeout: 10), "Edit Session didn't close.")
        XCTAssertNil(AXDriver.find("connection.discard"), "Edit Session asked before saving.")
        let renamed = AppHarness.spin(timeout: 5) {
            AXDriver.find(row)?.accessibilityLabel?.contains("-renamed") == true
        }
        XCTAssertTrue(renamed, "The session's new name wasn't saved.")
    }

    private func openAndRename() throws -> Bool {
        XCTAssertTrue(TouchDriver.swipe(row, from: 0.85, to: 0.35, timeout: 5))
        _ = try XCTUnwrap(Sched2.button("Edit", timeout: 2), "The session row offered no Edit.")
        XCTAssertTrue(TouchDriver.tap("Edit"))
        _ = try XCTUnwrap(AXDriver.waitFor(fieldKey, timeout: 5))
        let field = try XCTUnwrap(AXDriver.textInput(fieldKey) as? UITextField)
        XCTAssertFalse(field.isSecureTextEntry)
        XCTAssertNil(AXDriver.find("connection.save"), "Edit Session still has a Save.")
        XCTAssertTrue(TouchDriver.tap(fieldKey))
        _ = try XCTUnwrap(KeyboardDriver.waitForShown(timeout: 3))
        // Use the caret the touch gave us, not a programmatically forced insertion point.
        guard KeyboardAppProbe.isUp, field.isFirstResponder, field.text == "base",
              let selection = field.selectedTextRange, selection.isEmpty,
              field.compare(selection.end, to: field.endOfDocument) == .orderedSame else {
            XCTFail("The touch didn't put the caret at the end of the seeded name.")
            return false
        }
        for character in "-renamed" {
            field.insertText(String(character))
            AppHarness.spin(timeout: 0.05)
        }
        XCTAssertTrue(KeyboardAppProbe.isUp && field.isFirstResponder)
        XCTAssertTrue(field.text == "base-renamed", "Typing didn't append to the seeded name.")
        return true
    }

    private func pullFromBar() throws -> Bool {
        let bar = try XCTUnwrap(AXDriver.navigationBar("Edit Session", timeout: 2))
        let window = try XCTUnwrap(AppHarness.root)
        let frame = bar.convert(bar.bounds, to: nil)
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let destination = CGPoint(x: window.bounds.midX, y: window.bounds.minY + window.bounds.height * 0.98)
        let end = window.convert(destination, to: nil as UIWindow?)
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard bar.window != nil, distance.isFinite, distance > 0 else {
            XCTFail("invalid pull geometry")
            return false
        }
        FingerAppDriver.drag(from: start, to: end, press: 0.05, duration: TimeInterval(distance / 900), hold: 0)
        return true
    }
}
