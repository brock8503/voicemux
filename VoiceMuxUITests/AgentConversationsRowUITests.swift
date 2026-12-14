import XCTest

/// Settings > Agent's Conversations row at the largest text size: it reads its title and the count of saved
/// conversations, and no text in it is clipped.
@MainActor
final class AgentConversationsRowUITests: AgentUITestCase {
    func testTheConversationsRowWrapsWholeAndKeepsItsCountAtTheLargestTextSize() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_CHAT_LOG"] = "seed"
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        let conversations = app.buttons["agent.settings.conversations"]
        let reached = scrollSettings(maxDrags: 60) { isTappableInSettings(conversations) }
        XCTAssertTrue(reached, "Settings has no Conversations row")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "conversations-row"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertTrue(conversations.label.contains("Conversations"), conversations.label)
        XCTAssertTrue(conversations.label.contains("3"), "the row doesn't read the three saved conversations")
        let title = conversations.staticTexts["Conversations"].firstMatch
        XCTAssertTrue(title.exists, "the row has no Conversations title")
        // The face is monospaced: thirteen letters on one line are about six times as wide as tall; broken onto
        // two lines ("Conversation" over "s") they are about three times as wide.
        XCTAssertGreaterThan(
            title.frame.width, title.frame.height * 4.5,
            "Conversations broke onto more than one line: \(title.frame)"
        )
        let row = conversations.frame
        var clipped: [String] = []
        try app.performAccessibilityAudit(for: .textClipped) { issue in
            guard let element = issue.element, row.intersects(element.frame) else { return true }
            clipped.append(element.label)
            return true
        }
        XCTAssertEqual(clipped, [], "text in the Conversations row is clipped")
    }
}
