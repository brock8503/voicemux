import XCTest

/// In landscape the agent's sheet has one height, so the swipe down from the voice screen to the drawer bounces
/// back; the voice screen's "Show conversation" button does it instead, and the call stays on. In portrait the
/// swipe works and there is no button.
final class AgentVoiceShowConversationUITests: AgentUITestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private var button: XCUIElement { app.buttons["agent.voice.conversation"] }

    func testShowConversationTakesLandscapeVoiceToTheDrawerWithTheCallOn() {
        launchWithAgentScript("voice-captions")
        turn(to: .landscapeLeft)
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(button.waitForExistence(timeout: 3), "landscape voice has no Show conversation button")
        XCTAssertTrue(button.isHittable, "Show conversation can't be tapped: \(button.frame)")
        XCTAssertEqual(button.label, "Show conversation")

        button.tap()

        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 4), "Show conversation showed no drawer")
        XCTAssertTrue(voice.waitForNonExistence(timeout: 3), "the voice screen stayed up")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(transportLog().contains("end"), "showing the conversation ended the call: \(transportLog())")
    }

    func testPortraitVoiceHasNoShowConversationButton() {
        launchWithAgentScript("voice-captions")
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(button.exists, "portrait voice shows Show conversation, though its swipe works")
    }

    private func turn(to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let wantsLandscape = orientation.isLandscape
        let deadline = Date().addingTimeInterval(5)
        while (app.frame.width > app.frame.height) != wantsLandscape, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(app.frame.width > app.frame.height, wantsLandscape, "the app didn't turn: \(app.frame)")
    }
}
