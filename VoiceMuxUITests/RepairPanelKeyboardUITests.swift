import XCTest

/// The Disconnected card sits above the composer and rides up with the keyboard, and its Reconnect is always
/// tappable: neither the composer nor the keyboard takes the tap. The simulated server breaks the control protocol a
/// while after the attach, which ends the session with "Something went wrong"; a reconnect comes up as usual.
final class RepairPanelKeyboardUITests: VoiceMuxUITestCase {
    func testReconnectWorksWithTheKeyboardUp() {
        let (panel, field) = openComposerOnABrokenSession()
        field.tap()
        XCTAssertTrue(waitForKeyboard(), "the keyboard didn't come up")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach("keyboard-up")

        assertAboveTheComposerAndKeyboard(panel, field: field)
        tapReconnectAndWaitForTheSession(panel)
    }

    func testReconnectWorksWithTheKeyboardDown() {
        let (panel, field) = openComposerOnABrokenSession()
        hideKeyboard()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attach("keyboard-down")

        assertAboveTheComposerAndKeyboard(panel, field: field)
        tapReconnectAndWaitForTheSession(panel)
    }

    // MARK: Helpers

    /// Opens the composer with a draft, as on the user's phone, and waits for the session to break.
    private func openComposerOnABrokenSession() -> (panel: XCUIElement, field: XCUIElement) {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_ABORT_AFTER"] = "6"
        launchSeededSimulatorTerminal()
        // The card's identifier covers its buttons', so Reconnect is found by its title.

        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        field.tap()
        XCTAssertTrue(waitForKeyboard(), "the keyboard didn't come up for the draft")
        field.typeText("a draft to keep")
        hideKeyboard()

        let panel = app.descendants(matching: .any)["terminal.status.failed"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 20), "the session never broke")
        XCTAssertTrue(app.buttons["Reconnect"].waitForExistence(timeout: 5), "no Reconnect")
        return (panel, field)
    }

    /// Drags the composer's grabber down, which hides the keyboard and leaves the composer open.
    private func hideKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        dragComposerGrabber()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard didn't go down")
    }

    private func waitForKeyboard() -> Bool {
        app.keyboards.firstMatch.waitForExistence(timeout: 5)
    }

    /// The card is on screen, wholly above the composer and any keyboard, and its Reconnect can be tapped.
    private func assertAboveTheComposerAndKeyboard(
        _ panel: XCUIElement,
        field: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reconnect = app.buttons["Reconnect"]
        XCTAssertTrue(panel.exists, "the card went away", file: file, line: line)
        XCTAssertTrue(reconnect.isHittable, "Reconnect can't be tapped", file: file, line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(panel.frame.minY, window.minY, "the card is off the top", file: file, line: line)
        // The composer's whole panel starts above its field; the card ends above the field's top, less its
        // panel's top padding.
        XCTAssertLessThanOrEqual(reconnect.frame.maxY, field.frame.minY - 8,
                                 "Reconnect is under the composer: \(reconnect.frame) vs \(field.frame)",
                                 file: file, line: line)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertLessThanOrEqual(panel.frame.maxY, keyboard.frame.minY,
                                     "the card is under the keyboard: \(panel.frame) vs \(keyboard.frame)",
                                     file: file, line: line)
        }
    }

    private func tapReconnectAndWaitForTheSession(
        _ panel: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        app.buttons["Reconnect"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Reconnect didn't fire", file: file, line: line)
        let ready = app.descendants(matching: .any)["terminal.status.ready"].firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 20), "the session didn't come back", file: file, line: line)
        XCTAssertFalse(panel.exists, "the session broke again", file: file, line: line)
        attach("reconnected")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
