import XCTest

/// The agent's sheet in landscape, where the screen is short: everything on it fits between its top edge and the
/// screen's bottom and can be tapped, at both heights.
final class AgentLandscapeUITests: AgentUITestCase {
    private static var readPaneReply: [String: Any] { [
        "readPane": ["pane": "%0", "text": "GET /health 200", "truncated": false],
    ] }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    /// The voice screen's top row (the breadcrumbs and the navigation button) and its controls.
    func testTheVoiceScreenFitsInLandscape() {
        launchWithAgentScript("voice-captions", recordControl: true, controlReplies: Self.readPaneReply)
        turnToLandscape()
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitToExist(timeout: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot("voice-landscape")

        let window = app.windows.firstMatch.frame
        for id in ["agent.voice.navigation.title.session", "agent.voice.navigation.title", "agent.voice.navigation",
                   "agent.voice.mute", "agent.voice.end"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitToExist(timeout: 3), "\(id) is missing")
            XCTAssertTrue(button.isHittable, "\(id) can't be tapped: \(button.frame)")
            XCTAssertGreaterThanOrEqual(button.frame.minY, max(voice.frame.minY, window.minY),
                                        "\(id) is cut off at the top: \(button.frame), sheet \(voice.frame)")
            XCTAssertLessThanOrEqual(button.frame.maxY, window.maxY, "\(id) is cut off at the bottom: \(button.frame)")
        }
    }

    /// The text drawer, the sheet's lower height: its voice button and its composer.
    func testTheTextDrawerFitsInLandscape() {
        launchWithAgentScript("echo")
        turnToLandscape()
        openAgentDrawer()
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        attachScreenshot("drawer-landscape")

        let window = app.windows.firstMatch.frame
        let voice = app.buttons["agent.drawer.voice"]
        let field = app.textViews["agent.composer.field"]
        for (name, element) in [("agent.drawer.voice", voice), ("agent.composer.field", field)] {
            XCTAssertTrue(element.waitToExist(timeout: 3), "\(name) is missing")
            XCTAssertGreaterThanOrEqual(element.frame.minY, max(drawer.frame.minY, window.minY),
                                        "\(name) is cut off at the top: \(element.frame), drawer \(drawer.frame)")
            XCTAssertLessThanOrEqual(element.frame.maxY, window.maxY, "\(name) is cut off at the bottom: \(element.frame)")
        }
        XCTAssertTrue(voice.isHittable, "the voice button can't be tapped: \(voice.frame)")
        // A tap on the composer gives it the keyboard.
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "tapping the composer didn't bring up the keyboard")
    }

    /// Turns the phone on its side and waits for the agent's bar to settle there: a tap while the rotation is
    /// still running finds no hit point for the bar's button ({-1, -1}) and is lost.
    private func turnToLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let dock = app.buttons["agent.dock"]
        let settled = NSPredicate { _, _ in dock.exists && dock.isHittable }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5),
                       .completed, "the agent's bar can't be tapped on its side: \(dock.frame)")
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
