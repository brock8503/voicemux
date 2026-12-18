import XCTest

/// A slow drag on the terminal composer's handle moves the composer one way, with the finger. The handle rides on
/// the composer's top, so a drag measured from the handle saw the composer's own move and sent it back every frame
/// (user, 2026-12-18): the top jittered by about 5 px while the finger moved smoothly.
final class ComposerHandleDragUITests: VoiceMuxUITestCase {
    private static let text = "A message long enough to grow the composer up to its three quarter stop, so a drag on "
        + "the handle has room to move it down. It keeps going for a while so the text fills several lines. And it "
        + "goes on a little more, line after line, until the composer and the keyboard fill most of the screen. More "
        + "words follow, and more again, so the composer surely reaches the stop before the drag begins."

    private var bar: XCUIElement { app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch }

    func testASlowDragOnTheHandleMovesTheComposerOneWay() {
        XCUIDevice.shared.orientation = .portrait
        launchSeededSimulatorTerminal(attachesTmux: false)
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        continuePastKeyboardTutorial()
        XCTAssertTrue(bar.waitForExistence(timeout: 3))
        for chunk in (Self.text + " " + Self.text).split(separator: ".") {
            field.typeText(String(chunk) + ".")
        }
        settle()
        let top = bar.frame.minY
        XCTAssertEqual(bar.value as? String, "drag turns 0", "the composer turned before the drag")

        let handle = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 3))
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 240)),
            withVelocity: XCUIGestureVelocity(80), thenHoldForDuration: 0.3
        )
        settle()

        XCTAssertGreaterThan(bar.frame.minY, top + 60, "the drag didn't move the composer down from \(top)")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the drag from the top stop hid the keyboard")
        XCTAssertEqual(bar.value as? String, "drag turns 0", "the composer jittered back and forth under the finger")
    }

    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
    }
}
