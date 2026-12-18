import XCTest

/// The terminal composer's height stops in portrait (user, 2026-12-17): it opens small and grows with its text until
/// it and the keyboard fill three quarters of the screen. A drag down on the handle stops at half first, and the next
/// drag hides the keyboard; new text pushes it back up; with the keyboard hidden it stops at the screen's middle.
final class ComposerHeightStopsUITests: VoiceMuxUITestCase {
    private static let text = "I want the composer to grow while I type so I can read the whole message back before I "
        + "send it along to the agent on the other side of this terminal. When the message is long it should keep "
        + "growing until the composer and the keyboard together fill three quarters of the screen, and then the text "
        + "scrolls inside it. Swiping down on the handle steps it back to half the screen, then hides the keyboard."

    private var bar: XCUIElement { app.descendants(matching: .any)["terminal.composer.bounds"].firstMatch }
    private var screenHeight: CGFloat { app.windows.firstMatch.frame.height }

    func testTheComposerGrowsToItsStopAndADragStopsAtHalfBeforeTheKeyboardGoes() {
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
        let idleTop = bar.frame.minY
        for chunk in (Self.text + " " + Self.text).split(separator: ".") {
            field.typeText(String(chunk) + ".")
        }
        settle()
        XCTAssertLessThan(bar.frame.minY, idleTop - 100, "the composer didn't grow from \(idleTop): \(bar.frame)")
        XCTAssertEqual(bar.frame.minY, screenHeight / 4, accuracy: 24, "not at the three-quarter stop: \(bar.frame)")

        dragDownToHalf()

        field.typeText(" And a few more words, enough to grow the composer by a line or two once again.")
        settle()
        XCTAssertLessThan(bar.frame.minY, screenHeight / 2 - 10, "new text didn't push it back up: \(bar.frame)")

        dragHandle(by: 400)
        XCTAssertTrue(app.keyboards.firstMatch.exists, "a drag from above half hid the keyboard")
        dragDownToHalf()
        dragHandle(by: 400)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "the drag at half kept the keyboard")
        settle()
        XCTAssertGreaterThanOrEqual(
            bar.frame.minY, screenHeight / 2 - 1, "over half with the keyboard down: \(bar.frame)"
        )
    }

    /// Drags down from above half until the composer stops there, keeping the keyboard. The drag follows the
    /// finger, so a drag the simulator delivers short stops short: a second drag is given to reach half.
    private func dragDownToHalf() {
        for _ in 0..<2 where abs(bar.frame.minY - screenHeight / 2) > 24 {
            dragHandle(by: 400)
            XCTAssertTrue(app.keyboards.firstMatch.exists, "a drag from above half hid the keyboard")
        }
        XCTAssertEqual(bar.frame.minY, screenHeight / 2, accuracy: 24, "not at the half stop: \(bar.frame)")
    }

    private func dragHandle(by points: CGFloat) {
        let handle = app.descendants(matching: .any)["terminal.composer.keyboard-dismiss"].firstMatch
        guard handle.waitForExistence(timeout: 3) else { return XCTFail("no handle") }
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)),
            withVelocity: XCUIGestureVelocity(300), thenHoldForDuration: 0.2
        )
        settle()
    }

    private func settle() {
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
    }
}
