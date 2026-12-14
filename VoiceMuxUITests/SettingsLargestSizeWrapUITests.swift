import XCTest

/// At the largest text size, Settings' words break between words or not at all: never mid-word beside an icon,
/// a stepper or a chevron. The face is monospaced, so a line of n letters is about n / 2 times as wide as tall,
/// and a word broken over lines shows as a frame much narrower for its height.
final class SettingsLargestSizeWrapUITests: VoiceMuxUITestCase {
    private func openSettings(environment: [String: String] = [:]) {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment.merge(environment, uniquingKeysWith: { _, new in new })
        launchSimulatorApp()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func assertOneLine(
        _ text: XCUIElement, widthOverHeight: CGFloat, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(text.exists, "no \(what)", file: file, line: line)
        XCTAssertGreaterThan(
            text.frame.width, text.frame.height * widthOverHeight,
            "\(what) broke onto more than one line: \(text.frame)", file: file, line: line
        )
    }

    func testAcknowledgementsStaysOneWord() {
        openSettings()
        let row = app.buttons["settings.acknowledgements"]
        XCTAssertTrue(scrollSettings(maxDrags: 80) { isTappableInSettings(row) }, "no Acknowledgements row")
        attachScreenshot("acknowledgements-ax5")
        // Sixteen letters: about eight times as wide as tall on one line, under three broken over two. A word
        // cut short ("Acknowledgemen…") is one line too, and its label still reads whole: the screenshot shows it.
        assertOneLine(row.staticTexts["Acknowledgements"].firstMatch, widthOverHeight: 5, "Acknowledgements")
        XCTAssertLessThanOrEqual(row.frame.maxX, app.windows.firstMatch.frame.maxX + 0.5, "the row runs off")
    }

    func testShellHistoryCountStaysOnOneLine() {
        openSettings()
        // A stepper is never hittable, so it's sought on screen, as ShellHistoryUITests does.
        let stepper = app.steppers["settings.shellHistoryLimit"]
        XCTAssertTrue(
            scrollSettings(maxDrags: 40) { stepper.exists && settingsForm.frame.contains(stepper.frame) },
            "no Shell History stepper"
        )
        attachScreenshot("shell-history-ax5")
        let count = settingsForm.staticTexts["Last 50 commands"].firstMatch
        // Sixteen characters: about eight times as wide as tall on one line.
        assertOneLine(count, widthOverHeight: 5, "the command count")
        let title = settingsForm.staticTexts["Shell History"].firstMatch
        XCTAssertTrue(title.exists, "no Shell History title")
        XCTAssertEqual(count.frame.minX, title.frame.minX, accuracy: 1, "the count doesn't line up under the title")
    }

    func testAFailedSendsBadgeStaysOnOneLine() {
        openSettings(environment: ["VOICEMUX_UI_TEST_COMPOSER_HISTORY": "failed"])
        let link = app.buttons["settings.composer-history"]
        XCTAssertTrue(scrollSettings(maxDrags: 40) { isTappableInSettings(link) }, "no Composer History row")
        link.tap()
        let entry = app.buttons.matching(identifier: "composer-history.entry").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), "the seeded message isn't in the history")
        XCTAssertEqual(entry.value as? String, "Failed to send")
        attachScreenshot("composer-history-failed-ax5")
        // "Failed to send", fourteen characters: about seven times as wide as tall on one line, about one
        // broken over three ("Faile", "d to", "send").
        assertOneLine(entry.staticTexts["Failed to send"].firstMatch, widthOverHeight: 4, "the Failed to send badge")
    }
}
