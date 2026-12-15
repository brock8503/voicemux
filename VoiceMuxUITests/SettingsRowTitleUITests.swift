import XCTest

/// At the accessibility text sizes a Settings link row with an icon gives its title the row's full width, so a
/// one-word title such as Shortcuts stays whole instead of breaking mid-word beside the icon and the chevron.
final class SettingsRowTitleUITests: VoiceMuxUITestCase {
    private func openSettings(contentSize: String) {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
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

    func testAtTheLargestSizeShortcutsStaysOneWord() {
        openSettings(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let row = app.buttons["settings.shortcuts"]
        XCTAssertTrue(scrollSettings(maxDrags: 60) { isTappableInSettings(row) }, "no Shortcuts row")
        attachScreenshot("shortcuts-ax5")
        // The row's label is its title alone, without the icon's symbol name ("keyboard, Shortcuts"). What
        // VoiceOver says is checked by ear on a phone: XCUITest 26 lists hidden elements too.
        XCTAssertEqual(row.label, "Shortcuts", "the row's label is more than its title")
        let title = row.staticTexts["Shortcuts"].firstMatch
        XCTAssertTrue(title.exists, "the row has no Shortcuts title")
        // The face is monospaced: nine letters on one line are about four times as wide as tall; broken onto
        // two lines they are about two and a half times as wide.
        XCTAssertGreaterThan(
            title.frame.width, title.frame.height * 3,
            "Shortcuts broke onto more than one line: \(title.frame)"
        )
        XCTAssertLessThanOrEqual(row.frame.maxX, app.windows.firstMatch.frame.maxX + 0.5, "the row runs off")
    }

    /// A setup row's badge is a chip: at the largest size it stays one line under the title instead of breaking
    /// "not set up" a word a line beside it (flex-ba tf113, settings-ax5-11.png).
    func testAtTheLargestSizeASetupBadgeStaysOneLine() {
        openSettings(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let row = app.descendants(matching: .any)["settings.setup.voice"].firstMatch
        XCTAssertTrue(scrollSettings(maxDrags: 60) { isTappableInSettings(row) }, "no Set up voice row")
        attachScreenshot("setup-voice-ax5")
        XCTAssertEqual(row.value as? String, "not set up")
        let badge = row.descendants(matching: .staticText)["not set up"].firstMatch
        XCTAssertTrue(badge.exists, "the row lists no badge text: \(row.debugDescription)")
        // Ten letters of the monospaced face on one line are about six times as wide as tall; a word a line, under
        // two.
        XCTAssertGreaterThan(badge.frame.width, badge.frame.height * 3, "the badge wrapped: \(badge.frame)")
    }
}
