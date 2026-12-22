import UIKit
import XCTest
@testable import VoiceMux

/// A server form field's Clear button takes no more taps left of its glyph than the bare glyph does: a tap in the
/// text near its end, to place the cursor there, stays the field's. (ConnectionFieldClearHitUITests' tap test, moved
/// in process: a real touch, with the text inserted into the focused field. The accessibility audit of Clear's size
/// stays in XCUI.)
@MainActor
final class ConnectionFieldClearHitAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testATapJustLeftOfClearKeepsTheText() {
        AppHarness.launch([:])
        Sched2.button("library.empty.add-server", timeout: 10)
        XCTAssertTrue(TouchDriver.tap("library.empty.add-server"), "no Add Server")
        XCTAssertNotNil(AXDriver.waitFor("connection.host", timeout: 10), "no host field")
        XCTAssertTrue(TouchDriver.tap("connection.host"), "no host field to tap")
        XCTAssertNotNil(KeyboardDriver.waitForShown(), "no keyboard")
        guard let field = AXDriver.textInput("connection.host") as? UITextField else {
            return XCTFail("the host isn't a text field")
        }
        // The touch, not the test, gave the field the keys.
        XCTAssertTrue(field.isFirstResponder, "a touch on the host didn't focus it")
        field.insertText("example.com")
        guard let clear = AXDriver.waitForSettled("connection.host.clear", timeout: 3) else {
            return XCTFail("no Clear while typing")
        }
        XCTAssertTrue(Sched2.isButton(clear), "Clear isn't a button")
        // A tap in the text at its very end, 2 pt inside the field's own frame, must stay the field's: Clear's target
        // may grow up, down and right of its glyph, never over the field. On a device iOS widens a small button's
        // hit area by up to 12 pt, which a tap here, at a point with no widening, stands in for. Clear's own frame
        // can't place the tap: a target grown left moves it too.
        let text = field.convert(field.bounds, to: nil)
        TouchDriver.tap(at: CGPoint(x: text.maxX - 2, y: text.midY))
        AppHarness.spin(timeout: 0.5)
        XCTAssertEqual(field.text, "example.com", "a tap left of Clear changed the host")
        XCTAssertTrue(field.isFirstResponder, "a tap left of Clear took the focus from the host")
        XCTAssertNotNil(AXDriver.find("connection.host.clear"), "a tap left of Clear hid Clear")
    }
}
