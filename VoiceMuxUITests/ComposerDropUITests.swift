import XCTest

/// Files and pictures dropped on the terminal join the composer's draft as attachments, the first ten in order,
/// with the composer opened for them. XCUITest can't drag from another app, so the app drops them itself
/// (`VOICEMUX_DEBUG_COMPOSER_DROP`) through the same handler a drop reaches.
final class ComposerDropUITests: VoiceMuxUITestCase {
    private func launch(dropping count: Int) {
        app.launchEnvironment["VOICEMUX_DEBUG_COMPOSER_DROP"] = "\(count)"
        launchSeededSimulatorTerminal(attachesTmux: false)
        XCTAssertTrue(app.otherElements["terminal.screen"].waitForExistence(timeout: 5))
    }

    private var droppedChips: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Preview Dropped"))
    }

    private func waitForChips(_ count: Int, timeout: TimeInterval = 15) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if droppedChips.count == count { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return droppedChips.count == count
    }

    private func screenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testADropOnTheClosedComposerOpensItAndAttachesEachPicture() {
        launch(dropping: 3)
        let field = app.textViews["terminal.composer.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The drop opens the composer.")
        XCTAssertTrue(waitForChips(3), "Each dropped picture is an attachment: \(droppedChips.debugDescription)")
        // The line of text dropped with them is not an attachment, and not typed into the draft either.
        XCTAssertFalse((field.value as? String ?? "").contains("a line of text"))
        screenshot("composer-drop-3")
    }

    func testADropOfMoreThanTenAttachesTheFirstTenAndSaysSo() {
        launch(dropping: 12)
        XCTAssertTrue(app.staticTexts["Added the first 10. Drop the rest after."].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForChips(10), "\(droppedChips.count) attached")
        let first = droppedChips.element(boundBy: 0).label
        XCTAssertTrue(first.contains("Dropped 1"), first)
        screenshot("composer-drop-12")
    }
}
