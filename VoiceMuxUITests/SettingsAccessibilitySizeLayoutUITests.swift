import XCTest

/// At the largest text size, Settings' setup rows keep their sparkle beside the title, as "Run setup again" does,
/// and the theme preview puts its theme's name under "Preview" when both don't fit on a line, so no word breaks.
final class SettingsAccessibilitySizeLayoutUITests: VoiceMuxUITestCase {
    private func openSettings() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "voicemuxLight"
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

    func testASetupRowKeepsItsSparkleBesideItsTitle() {
        openSettings()
        let again = app.descendants(matching: .any)["settings.setup.run-again"].firstMatch
        let server = app.descendants(matching: .any)["settings.setup.server"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5), "no Run setup again")
        XCTAssertTrue(revealInSettings(server), "no Set up a server row")
        attachScreenshot("setup-rows-largest-text")
        // The sparkle is hidden from VoiceOver, but the XCUI tree still lists it. Beside the title it sits at the
        // row's middle; on a line of its own it sits at the row's top. (The title's frame starts at the sparkle
        // either way, so it can't tell.)
        let sparkle = server.images.firstMatch
        XCTAssertTrue(sparkle.exists, "no sparkle in Set up a server's row")
        XCTAssertEqual(
            sparkle.frame.midY, server.frame.midY, accuracy: server.frame.height * 0.15,
            "Set up a server's sparkle sits on a line of its own above its title: \(sparkle.frame) in \(server.frame)"
        )
    }

    func testThePreviewPutsItsThemesNameUnderPreviewWhereBothDontFit() {
        openSettings()
        let preview = settingsForm.staticTexts["Preview"].firstMatch
        XCTAssertTrue(revealInSettings(preview), "no Preview")
        let catppuccin = NSPredicate(format: "label BEGINSWITH %@", "Catppuccin")
        let name = settingsForm.staticTexts.matching(catppuccin).firstMatch
        XCTAssertTrue(revealInSettings(name), "no theme name")
        attachScreenshot("preview-caption-largest-text")
        XCTAssertGreaterThanOrEqual(
            name.frame.minY, preview.frame.maxY - 1,
            "the theme's name sits beside Preview, broken mid-word: \(name.frame) beside \(preview.frame)"
        )
    }
}
