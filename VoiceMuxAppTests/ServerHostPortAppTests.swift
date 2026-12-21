import UIKit
import XCTest
@testable import VoiceMux

/// A host typed with its port after a colon ("example.com:2222") is split as the host field is left: the host keeps
/// the name and Port gets the digits, on Add Server and on setup's server step. (ServerHostPortUITests, moved in
/// process: the real keyboard, and a real tap on the next field to leave the host.)
@MainActor
final class ServerHostPortAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAddServerMovesAPortTypedAfterTheHostToPort() {
        AppHarness.launch([:])
        let add = AXDriver.waitForSettled("library.empty.add-server", timeout: 10)
        XCTAssertEqual(add?.accessibilityTraits.contains(.button), true, "no Add Server button")
        XCTAssertTrue(TouchDriver.tap("library.empty.add-server"), "no Add Server to touch")
        typeHostThenLeave(host: "connection.host", next: "connection.username", typed: "example.com:2222")
        let moved = AppHarness.spin(timeout: 3) { text("connection.port") == "2222" }
        XCTAssertTrue(moved, "Port reads \(text("connection.port") ?? "-")")
        AppHarness.attachScreenshot("add-server-after", to: self)
        XCTAssertEqual(text("connection.host"), "example.com")
    }

    func testSetupServerStepMovesAPortTypedAfterTheHostToPort() {
        AppHarness.launch(["VOICEMUX_UI_TEST_SETUP_START": "server"])
        XCTAssertNotNil(AXDriver.waitFor("setup.page.server.connect", timeout: 10), "no server step")
        typeHostThenLeave(host: "setup.server.host", next: "setup.server.user", typed: "192.168.1.10:2200")
        let moved = AppHarness.spin(timeout: 3) { text("setup.server.port") == "2200" }
        XCTAssertTrue(moved, "Port reads \(text("setup.server.port") ?? "-")")
        AppHarness.attachScreenshot("setup-server-after", to: self)
        XCTAssertEqual(text("setup.server.host"), "192.168.1.10")
    }

    /// Taps the host field, types `typed` with the keyboard up, then taps the `next` field, as a finger leaves it.
    /// The keys go in only once the tap made the host field, a text field, the first responder with the keyboard up;
    /// nothing here focuses it but the tap.
    private func typeHostThenLeave(host: String, next: String, typed: String) {
        XCTAssertNotNil(AXDriver.waitFor(host, timeout: 10), "no \(host)")
        XCTAssertTrue(AXDriver.textInput(next) is UITextField, "\(next) isn't a text field")
        XCTAssertTrue(TouchDriver.tap(host), "no \(host) to tap")
        XCTAssertNotNil(KeyboardDriver.waitForShown(), "no keyboard")
        var input: (UIView & UITextInput)?
        let owned = AppHarness.spin(timeout: 3) {
            input = AXDriver.textInput(host)
            return KeyboardDriver.frame != nil && input?.isFirstResponder == true
        }
        guard owned, let field = input as? UITextField else {
            return XCTFail("the tap didn't give \(host), a text field, the keyboard: \(String(describing: input))")
        }
        field.insertText(typed)
        AppHarness.spin(timeout: 0.1)
        if let field = AXDriver.find(next), !AXDriver.isHittable(field) { AXDriver.scrollToVisible(field) }
        XCTAssertTrue(TouchDriver.tap(next), "no \(next) to tap")
        let left = AppHarness.spin(timeout: 3) { AXDriver.textInput(next)?.isFirstResponder == true }
        XCTAssertTrue(left, "the tap on \(next) didn't take the focus from \(host)")
    }

    /// The text field's text; nil when `key` isn't a text field.
    private func text(_ key: String) -> String? {
        let field = AXDriver.textInput(key) as? UITextField
        XCTAssertNotNil(field, "\(key) isn't a text field")
        return field?.text
    }
}
