import XCTest

/// A voice conversation quiet for 45 s hangs up and stands by on the dock, saying when it checks back in; the X
/// beside the orb stops the check-ins and the dock goes.
final class AgentStandbyUITests: AgentUITestCase {
    func testAQuietVoiceConversationStandsByOnTheDock() {
        // The script's read_pane answers at once: the simulated tmux doesn't answer its capture, and a tool still
        // running holds the quiet off, here until its 20 s timeout.
        launchWithAgentScript(
            "voice-captions", recordControl: true,
            controlReplies: ["readPane": ["pane": "%0", "text": "ok", "truncated": false]],
            checksInAfterSilence: true
        )
        startVoiceFromDock()
        XCTAssertTrue(app.otherElements["agent.voice"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForTransportLog(containing: "start(voice)", timeout: 5), "transport log: \(transportLog())")

        RunLoop.current.run(until: Date().addingTimeInterval(44))
        let line = app.staticTexts["agent.dock.line"]
        let standby = "Standing by. Next check-in in 2 min"
        XCTAssertTrue(line.waitForLabel(containing: standby, timeout: 10), "standby line: \(line.label)")
        XCTAssertTrue(waitForTransportLog(containing: "end", timeout: 5), "transport log: \(transportLog())")
        XCTAssertFalse(app.otherElements["agent.voice"].exists, "the voice screen stayed up")
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        let stop = app.buttons.matching(identifier: "agent.dock.stop.standby").firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 3), "no Stop in standby")
        stop.tap()
        let gone = NSPredicate(format: "exists == false")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: line)], timeout: 5), .completed)
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }
}
