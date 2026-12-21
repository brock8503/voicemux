import XCTest

/// Settings › About › What's New without a changelog. The list itself is ChangelogListAppTests.
final class ChangelogUITests: VoiceMuxUITestCase {
    func testABuildWithoutAChangelogSaysWhy() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_THEME": "dracula"]
        app.launch()
        openWhatsNew()
        XCTAssertTrue(app.staticTexts["Changelog is generated for TestFlight builds."].waitToExist(timeout: 5))
        attach(name: "whats-new-empty", theme: "dracula")
    }

    private func openWhatsNew() {
        let settingsButton = app.buttons["library.settings"]
        XCTAssertTrue(settingsButton.waitToExist(timeout: 5))
        settingsButton.tap()
        let link = app.buttons["settings.changelog"]
        XCTAssertTrue(settingsForm.waitToExist(timeout: 3))
        XCTAssertTrue(scrollSettings { isTappableInSettings(link) }, "\(link.frame)")
        link.tap()
    }

    private func attach(name: String, theme: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name)-\(theme)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
