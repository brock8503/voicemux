import XCTest

/// The drawer's composer takes the keyboard whenever it is tapped, with or without a conversation, and a swipe
/// down hides the keyboard before it docks the drawer.
final class AgentDrawerKeyboardUITests: AgentUITestCase {
    private var field: XCUIElement { app.textViews["agent.composer.field"] }
    private var drawer: XCUIElement { app.descendants(matching: .any)["agent.drawer"].firstMatch }
    private var keyboard: XCUIElement { app.keyboards.firstMatch }

    /// With no agent set up the conversation can't start, but the composer still types, the sheet rises with the
    /// keyboard, and Send keeps the draft under the drawer's set-up hint, without saying it twice.
    func testTheComposerTypesWithoutAnAgentAndSendSaysToSetItUp() {
        launchSeededSimulatorTerminal()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitToExist(timeout: 5))
        dock.tap()
        XCTAssertTrue(drawer.waitToExist(timeout: 3))
        XCTAssertTrue(field.waitToExist(timeout: 3))

        field.tap()
        XCTAssertTrue(keyboard.waitToExist(timeout: 5), "tapping the composer didn't bring up the keyboard")
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY, "the keyboard covers the composer")

        field.typeText("hello")
        app.buttons["agent.composer.send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["agent.setup"].firstMatch.waitToExist(timeout: 3),
                      "no set-up hint after Send")
        let kept = NSPredicate { _, _ in (self.field.value as? String) == "hello" }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: kept, object: nil)], timeout: 3),
                       .completed, "the draft wasn't kept: \(String(describing: self.field.value))")
        XCTAssertFalse(app.staticTexts["agent.drawer.status"].exists, "the drawer said it twice")
    }

    /// The first swipe down hides the keyboard and leaves the drawer; the next one docks it.
    func testTheFirstSwipeDownHidesTheKeyboardAndTheNextDocks() {
        launchWithAgentScript("echo")
        openAgentDrawer()
        XCTAssertTrue(field.waitToExist(timeout: 3))
        field.tap()
        XCTAssertTrue(keyboard.waitToExist(timeout: 5))

        drawer.swipeDown()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3), "the first swipe left the keyboard up")
        XCTAssertTrue(drawer.exists, "the first swipe docked the drawer")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(drawer.exists, "the drawer went after the keyboard")

        drawer.swipeDown()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 3), "the second swipe didn't dock the drawer")
        XCTAssertTrue(app.buttons["agent.dock"].waitToExist(timeout: 3))
    }
}
