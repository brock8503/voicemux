import XCTest

/// At the largest text size each tour card's words fit in the pager, under a demo that keeps its share, rather
/// than running out of the pager's fixed height and crushing the demo.
final class SetupTourLargeTextUITests: VoiceMuxUITestCase {
    func testTheCardsWordsFitAtTheLargestSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "tour"
        launchSimulatorApp()
        let pager = app.descendants(matching: .any)["setup.tour.pager"].firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 10), "no tour")
        let words = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Write with the full iOS keyboard'"))
            .firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 3), "no composer card words")
        for _ in 0..<4 where !(words.isHittable && words.frame.maxY < app.buttons["setup.primary"].frame.minY) {
            app.swipeUp(velocity: .slow)
        }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "tour-xxxl"
        shot.lifetime = .keepAlways
        add(shot)

        XCTAssertLessThanOrEqual(words.frame.maxY, pager.frame.maxY + 1, "the words run out of the pager")
        let demo = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '128 passed'")).firstMatch
        XCTAssertTrue(demo.exists, "no composer demo")
        XCTAssertGreaterThanOrEqual(words.frame.minY - pager.frame.minY, 140, "the demo has no room above the words")
    }
}
