import XCTest

/// Going to the background ends a voice conversation as its red X does: back from Home, the voice screen has gone
/// to the dock, whose line says the conversation ended.
final class AgentBackgroundEndUITests: AgentUITestCase {
    func testTheBackgroundEndsAVoiceConversation() {
        launchWithAgentScript("voice-captions", recordControl: true)
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 5), "transport log: \(transportLog())")
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        XCUIDevice.shared.press(.home)
        let left = app.wait(for: .runningBackground, timeout: 10)
            || app.wait(for: .runningBackgroundSuspended, timeout: 1)
        XCTAssertTrue(left, "the app didn't leave the foreground")
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 5), "transport log: \(transportLog())")
        let line = app.staticTexts["agent.dock.line"]
        XCTAssertTrue(line.waitForLabel(containing: "ended", timeout: 3), "no end line on return")
        XCTAssertFalse(app.otherElements["agent.voice"].exists, "the voice screen stayed up")
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }
}
