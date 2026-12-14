import XCTest

/// "Tap to review" at the largest text size, upright: the drawer's transcript is shorter than the approval card, so
/// it opens at the card's foot, with Run and Don't Run above the composer. The AX XXXL sweep (2026-12-14) found
/// them under the composer, out of reach.
@MainActor
final class AgentReviewLargeTextUITests: AgentUITestCase {
    func testReviewAtTheLargestTextSizeOpensAtTheCardsButtons() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript("review-approval-after-messages", recordControl: true)
        startAgentDocked()
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitToExist(timeout: 3))
        XCTAssertTrue(app.staticTexts["agent.dock.line"].waitForLabel(containing: "Tap to review", timeout: 5))
        dock.tap()

        let run = app.buttons["agent.approval.t1.run"]
        let shown = NSPredicate { _, _ in run.exists && run.isHittable }
        let result = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: shown, object: nil)], timeout: 4)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "review-large-text"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(result, .completed, "Run isn't reachable: \(run.frame)")
        let composer = app.textViews["agent.composer.field"]
        if composer.exists {
            XCTAssertLessThanOrEqual(run.frame.maxY, composer.frame.minY, "Run is under the composer")
        }
    }
}
