import XCTest

/// Settings > Agent > Conversations, the user's saved chat history: the seeded conversations by day, one opened as
/// its transcript, Keep and Clear Conversations, and both pages at the largest text size.
@MainActor
final class AgentChatLogUITests: AgentUITestCase {
    private var rows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'agent.chatlog.row.'"))
    }

    private func row(_ firstLine: String) -> XCUIElement {
        rows.matching(NSPredicate(format: "label BEGINSWITH %@", firstLine)).firstMatch
    }

    private func openConversations(largestText: Bool = false) {
        app.launchEnvironment["VOICEMUX_UI_TEST_CHAT_LOG"] = "seed"
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        let conversations = app.buttons["agent.settings.conversations"]
        let reached = scrollSettings(maxDrags: 60) { isTappableInSettings(conversations) }
        XCTAssertTrue(reached, "Settings has no Conversations row")
        conversations.tap()
        XCTAssertTrue(app.switches["agent.chatlog.saving"].waitToExist(timeout: 3), "Conversations didn't open")
    }

    func testConversationsListsSavedChatsByDayAndOpensOneAsItsTranscript() {
        openConversations()

        XCTAssertTrue(row("Rename the build window").waitToExist(timeout: 2))
        XCTAssertTrue(row("Rename the build window").label.contains("main > editor"), row("Rename").label)
        XCTAssertTrue(row("What's using the CPU?").label.hasSuffix("Home"), row("What's").label)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(app.staticTexts["Today"].exists || app.staticTexts["TODAY"].exists)
        XCTAssertTrue(app.staticTexts["Yesterday"].exists || app.staticTexts["YESTERDAY"].exists)

        row("Rename the build window").tap()

        XCTAssertTrue(app.staticTexts["agent.chatlog.place"].waitToExist(timeout: 3), "the transcript didn't open")
        XCTAssertEqual(app.staticTexts["agent.chatlog.place"].label, "main > editor")
        let asked = app.staticTexts["agent.bubble.seed-today-0"]
        let answered = app.staticTexts["agent.bubble.seed-today-3"]
        XCTAssertTrue(asked.exists && answered.exists, "the bubbles are missing")
        XCTAssertGreaterThan(asked.frame.midX, answered.frame.midX, "the user's bubble should be on the right")
        let ran = app.descendants(matching: .any)["agent.chatlog.tool.seed-today-1"]
        let failed = app.descendants(matching: .any)["agent.chatlog.tool.seed-today-2"]
        XCTAssertTrue(ran.exists && failed.exists, "the tool chips are missing")
        XCTAssertFalse(ran.label.contains("Failed"), ran.label)
        XCTAssertTrue(failed.label.hasSuffix("Failed"), "a failed step says so to VoiceOver: \(failed.label)")
        XCTAssertTrue(failed.label.contains("pane %3"), failed.label)
    }

    func testBothPagesPassTheTextAuditAtTheLargestTextSizeUprightAndOnTheirSide() throws {
        openConversations(largestText: true)
        XCTAssertTrue(row("Rename the build window").waitToExist(timeout: 2))
        // Both captions take two lines here; cut to two lines, the longer first line would leave the rows level.
        let long = row("Rename the build window").frame.height
        let short = row("Tail the deploy log")
        for _ in 0..<6 where !short.isHittable { app.swipeUp() }
        XCTAssertGreaterThan(long, short.frame.height, "the longer first line is cut off rather than wrapped")
        for _ in 0..<4 where !row("Rename the build window").isHittable { app.swipeDown() }
        try auditText("Conversations")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try auditText("Conversations on its side")

        XCUIDevice.shared.orientation = .portrait
        let opened = row("Rename the build window")
        for _ in 0..<4 where !opened.isHittable { app.swipeDown() }
        opened.tap()
        XCTAssertTrue(app.staticTexts["agent.chatlog.place"].waitToExist(timeout: 3))
        try auditText("the transcript")
    }

    /// Fails on text the audit finds clipped or not following Dynamic Type, naming each element.
    private func auditText(_ page: String) throws {
        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.textClipped, .dynamicType]) { issue in
            issues.append("\(issue.auditType): \(issue.element?.identifier ?? "") \(issue.element?.label ?? "")")
            return true
        }
        XCTAssertEqual(issues, [], "\(page) at AX5")
    }
}
