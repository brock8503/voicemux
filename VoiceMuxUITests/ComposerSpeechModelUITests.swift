import XCTest

/// Settings' "Speech model (experimental)": Apple's recogniser by default, and a pick that is kept.
final class ComposerSpeechModelUITests: VoiceMuxUITestCase {
    func testTheSpeechModelRowOpensTheListAndKeepsAPick() {
        let row = openSpeechModelRow()
        XCTAssertTrue(row.label.contains("Apple"), "row: \(row.label)")
        attach("settings row")
        row.tap()

        let apple = app.buttons["settings.speechModel.apple"]
        let withWords = app.buttons["settings.speechModel.appleWithWords"]
        XCTAssertTrue(withWords.waitToExist(timeout: 3), "the list didn't open")
        // The simulator keeps an earlier run's pick, so start from Apple, the default.
        apple.tap()
        XCTAssertTrue(apple.isSelected)
        attach("list, Apple")
        withWords.tap()
        XCTAssertTrue(withWords.isSelected)
        XCTAssertFalse(apple.isSelected)
        attach("list, with words")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitToExist(timeout: 3))
        XCTAssertTrue(row.label.contains("Apple with terminal words"), "row: \(row.label)")
        row.tap()
        XCTAssertTrue(apple.waitToExist(timeout: 3))
        apple.tap()
    }

    /// The row and the list at the largest text size (AX5): titles and details wrap rather than cut.
    func testTheRowAndListReadAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let row = openSpeechModelRow()
        attach("settings row AX5")
        row.tap()
        let withWords = app.buttons["settings.speechModel.appleWithWords"]
        XCTAssertTrue(withWords.waitToExist(timeout: 3), "the list didn't open")
        attach("list AX5")
    }

    private func openSpeechModelRow() -> XCUIElement {
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let row = app.buttons["settings.speechModel"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Speech model row isn't on screen")
        return row
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
