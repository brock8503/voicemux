import XCTest

/// A message sent from a composer shows in Settings' Composer History, and a tap copies it.
final class ComposerHistoryUITests: AgentUITestCase {
    func testASentMessageShowsInTheHistoryAndATapCopiesIt() {
        launchWithAgentScript("echo")
        openAgentDrawer()
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("history probe \(UUID().uuidString.prefix(6))")
        // What the field holds, which is what goes: typing on a busy runner can swap letters.
        let sent = (field.value as? String) ?? ""
        XCTAssertFalse(sent.isEmpty)
        app.buttons["agent.composer.send"].tap()
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "echo: \(sent)")).firstMatch
                .waitForExistence(timeout: 8),
            "the message wasn't sent"
        )

        // Docked first: a swipe hides the keyboard, the next docks the drawer.
        let drawer = app.descendants(matching: .any)["agent.drawer"].firstMatch
        for _ in 0..<3 where drawer.exists { drawer.swipeDown() }
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "the drawer didn't dock")
        goHomeThroughMenu()
        app.buttons["library.settings"].tap()
        let link = app.buttons["settings.composer-history"]
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        for _ in 0..<10 where !link.exists || !link.isHittable { settingsForm.swipeUp() }
        link.tap()

        let entry = app.buttons.matching(identifier: "composer-history.entry")
            .containing(NSPredicate(format: "label CONTAINS %@", sent)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "the message isn't in the history")
        XCTAssertEqual(entry.value as? String, "Sent")
        XCTAssertTrue(entry.label.contains("Agent"), "no target: \(entry.label)")

        let toast = app.staticTexts["composer-history.toast"]
        // A long press offers what the mock shows.
        entry.press(forDuration: 1.2)
        for title in ["Copy", "Insert into Composer", "Share", "Delete"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 3), "no \(title) in the menu")
        }
        app.buttons["Copy"].tap()
        XCTAssertTrue(app.buttons["Insert into Composer"].waitForNonExistence(timeout: 3), "the menu stayed")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))

        // A tap copies, as the menu's Copy does, and says so.
        entry.tap()
        XCTAssertTrue(toast.waitForExistence(timeout: 3))
        XCTAssertEqual(toast.label, "Copied")
    }
}
