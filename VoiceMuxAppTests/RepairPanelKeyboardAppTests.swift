import UIKit
import XCTest
@testable import VoiceMux

/// With the keyboard down, the Disconnected card sits above the composer and its Reconnect is tappable: the
/// composer doesn't take the tap (the keyboard-up case stays a UI test). The simulated server breaks the control
/// protocol a while after the attach, which ends the session with "Something went wrong"; a reconnect comes up as
/// usual.
/// (RepairPanelKeyboardUITests' keyboard-down test, moved in process: real touches.)
@MainActor
final class RepairPanelKeyboardAppTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testReconnectWorksWithTheKeyboardDown() {
        openComposerOnABrokenSession()
        hideKeyboard()
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("keyboard-down", to: self)

        assertAboveTheComposerAndKeyboard()
        tapReconnectAndWaitForTheSession()
    }

    // MARK: Helpers

    /// Opens the composer with a draft, as on the user's phone, and waits for the session to break.
    private func openComposerOnABrokenSession() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_OPTIONS": "{}",
            "VOICEMUX_UI_TEST_TMUX_ABORT_AFTER": "6"
        ])
        let toggle = AXDriver.waitForSettled("terminal.composer.toggle", timeout: 10)
        XCTAssertEqual(toggle?.accessibilityTraits.contains(.button), true, "no composer toggle button")
        // A touch opens the composer (a text view), another focuses it, and the draft goes in as keys do, once the
        // composer owns the keyboard.
        ComposerAppSteps.open()
        ComposerAppSteps.focus()
        ComposerAppSteps.type("a draft to keep")
        XCTAssertEqual(ComposerAppSteps.text, "a draft to keep", "the draft didn't reach the composer")
        hideKeyboard()

        XCTAssertNotNil(AXDriver.waitFor("terminal.status.failed", timeout: 20), "the session never broke")
        let reconnect = AXDriver.waitFor("Reconnect", timeout: 5)
        XCTAssertNotNil(reconnect, "no Reconnect")
        XCTAssertEqual(reconnect?.accessibilityTraits.contains(.button), true, "Reconnect isn't a button")
    }

    /// Drags the composer's grabber down, which hides the keyboard and leaves the composer open.
    private func hideKeyboard() {
        guard KeyboardDriver.frame != nil else { return }
        guard let grabber = AXDriver.waitFor("terminal.composer.keyboard-dismiss", timeout: 3) else {
            return XCTFail("terminal.composer grabber missing")
        }
        let frame = grabber.accessibilityFrame
        let start = CGPoint(x: frame.midX, y: frame.midY)
        TouchDriver.drag(from: start, to: CGPoint(x: start.x, y: start.y + 60))
        XCTAssertTrue(KeyboardDriver.waitForHidden(), "the keyboard didn't go down")
    }

    /// The card is on screen, wholly above the composer and any keyboard, and its Reconnect can be tapped.
    private func assertAboveTheComposerAndKeyboard(file: StaticString = #filePath, line: UInt = #line) {
        guard let window = AppHarness.root,
              let panel = AXDriver.waitForSettled("terminal.status.failed", timeout: 3),
              let reconnect = AXDriver.find("Reconnect"),
              let field = AXDriver.find("terminal.composer.field") else {
            return XCTFail("the card or the composer went away", file: file, line: line)
        }
        XCTAssertTrue(AXDriver.isHittable(reconnect), "Reconnect can't be tapped", file: file, line: line)
        let panelFrame = window.convert(panel.accessibilityFrame, from: nil)
        let reconnectFrame = window.convert(reconnect.accessibilityFrame, from: nil)
        let fieldFrame = window.convert(field.accessibilityFrame, from: nil)
        XCTAssertGreaterThan(panelFrame.minY, window.bounds.minY, "the card is off the top", file: file, line: line)
        // The composer's whole panel starts above its field; the card ends above the field's top, less its
        // panel's top padding.
        XCTAssertLessThanOrEqual(reconnectFrame.maxY, fieldFrame.minY - 8,
                                 "Reconnect is under the composer: \(reconnectFrame) vs \(fieldFrame)",
                                 file: file, line: line)
        if let keyboard = KeyboardDriver.frame {
            XCTAssertLessThanOrEqual(panelFrame.maxY, keyboard.minY,
                                     "the card is under the keyboard: \(panelFrame) vs \(keyboard)",
                                     file: file, line: line)
        }
    }

    private func tapReconnectAndWaitForTheSession(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(TouchDriver.tap("Reconnect"), "no Reconnect to tap", file: file, line: line)
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.status.failed", timeout: 5), "Reconnect didn't fire",
                      file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor("terminal.status.ready", timeout: 20), "the session didn't come back",
                        file: file, line: line)
        XCTAssertNil(AXDriver.find("terminal.status.failed"), "the session broke again", file: file, line: line)
        AppHarness.attachScreenshot("reconnected", to: self)
    }
}
