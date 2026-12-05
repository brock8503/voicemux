import XCTest

/// The terminal composer's Send is on with nothing written, and sends the pane Enter alone, as an empty line at the
/// prompt. The simulated server's input probe shows what the pane received.
final class ComposerEmptyEnterUITests: VoiceMuxUITestCase {
    func testAnEmptySendIsExactlyOneEnter() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_INPUT_PROBE"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_OPTIONS"] = "{}"
        launchSeededSimulatorTerminal()

        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the composer didn't open")
        XCTAssertEqual(field.value as? String ?? "", "", "the draft isn't empty")

        let send = app.buttons["terminal.composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled, "Send is off with nothing written")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "composer-empty-send"
        shot.lifetime = .keepAlways
        add(shot)
        send.tap()

        let received = app.descendants(matching: .any)["simulated-tmux.received-input"].firstMatch
        XCTAssertTrue(received.waitForExistence(timeout: 5), "tmux received nothing")
        let enter = expectation(for: NSPredicate(format: "value == %@", #"\r"#), evaluatedWith: received)
        XCTAssertEqual(XCTWaiter().wait(for: [enter], timeout: 5), .completed,
                       "tmux received \(String(describing: received.value)), not one Enter")
        // Nothing more follows it.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(received.value as? String, #"\r"#)
        XCTAssertTrue(send.isEnabled, "Send didn't come back")
    }
}
