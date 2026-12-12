import XCTest

/// Text in the agent's drawer as it is spoken.
final class AgentLiveTranscriptUITests: AgentUITestCase {
    private func bubbles(_ prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "agent.bubble.\(prefix)"))
    }

    /// The user's line grows in one bubble as the words are transcribed, and the final words land in that bubble.
    func testTheUsersSpokenLineGrowsInPlace() {
        launchWithAgentScript("live-user-line")
        openAgentDrawer()
        triggerScriptedText("go")

        let line = bubbles("user-line").firstMatch
        XCTAssertTrue(line.waitForLabel(containing: "restart", timeout: 3), line.debugDescription)
        let identifier = line.identifier
        let top = line.frame.minY
        let grown = app.descendants(matching: .any)[identifier]
        XCTAssertTrue(grown.waitForLabel(containing: "restart the server", timeout: 3), grown.debugDescription)
        let settled = grown.waitForLabel(containing: "restart the server and check it", timeout: 3)
        XCTAssertTrue(settled, grown.debugDescription)
        XCTAssertEqual(bubbles("user-line").count, 1)
        XCTAssertEqual(bubbles("script-user").count, 0)
        XCTAssertEqual(grown.frame.minY, top, accuracy: 30, "the line moved as it grew")
    }

    /// In a voice conversation shown in the drawer, the user's lines grow as they are heard, the agent's reply
    /// comes in with its voice rather than all at once, and the user cutting in leaves the reply where the voice
    /// stopped. The script waits five seconds first, for the swipe down to the drawer.
    func testAVoiceConversationShowsInTheDrawerAsItIsSpoken() {
        launchWithAgentScript("live-transcript")
        startVoiceFromDock()
        let voice = app.otherElements["agent.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 4))
        let top = voice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 6))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)))
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 4), "swiping voice down showed no drawer")

        let user = bubbles("user-line").firstMatch
        let heard = user.waitForLabel(containing: "restart the server and check it", timeout: 12)
        XCTAssertTrue(heard, user.debugDescription)
        let reply = bubbles("script-agent").firstMatch
        XCTAssertTrue(reply.waitForLabel(containing: "The server's", timeout: 5), reply.debugDescription)
        XCTAssertFalse(reply.label.contains("pool warning stopped."), "the reply showed whole ahead of its voice")
        XCTAssertTrue(reply.waitForLabel(containing: "pool warning stopped.", timeout: 8), reply.debugDescription)

        let cut = bubbles("script-agent").element(boundBy: 1)
        XCTAssertTrue(cut.waitForLabel(containing: "three warnings", timeout: 10), cut.debugDescription)
        let settled = bubbles("user-line").element(boundBy: 2)
        XCTAssertTrue(settled.waitForLabel(containing: "okay, that's enough", timeout: 8), settled.debugDescription)
        XCTAssertFalse(cut.label.contains("since the restart."), "the cut reply kept growing: \(cut.label)")
    }
}
