import XCTest

/// Toolbar & Composer's Apps rows read their app to VoiceOver, with or without a count beside it.
final class ToolbarProfileRowsUITests: VoiceMuxUITestCase {
    func testEachAppRowReadsItsTitle() {
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        launchSimulatorApp()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")

        let row = app.buttons["settings.toolbar-keys"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "Toolbar & Composer isn't on screen")
        row.tap()
        XCTAssertTrue(app.navigationBars["Toolbar & Composer"].waitForExistence(timeout: 3))
        let all = app.buttons["settings.inputs.profile.all"]
        for _ in 0..<4 where !(all.exists && all.isHittable) { app.swipeUp(velocity: .slow) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "apps-rows"
        shot.lifetime = .keepAlways
        add(shot)

        for (identifier, title) in [("default", "Default"), ("all", "All apps")] {
            let profile = app.buttons["settings.inputs.profile.\(identifier)"]
            XCTAssertTrue(profile.waitForExistence(timeout: 3), "no \(identifier) row")
            XCTAssertTrue(profile.label.hasPrefix(title), "the \(identifier) row reads \"\(profile.label)\"")
        }
    }
}
