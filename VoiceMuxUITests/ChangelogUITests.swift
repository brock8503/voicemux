import XCTest

/// Settings › About › What's New lists each build's changes, newest first, with the running build marked.
final class ChangelogUITests: VoiceMuxUITestCase {
    private static let fixture = """
    {"version":1,"builds":[\
    {"build":"486900","date":"2026-12-05T18:00:00+00:00","commit":"a","notes":["Say why a server or session failed, with a glyph and the fix","Add What's New to Settings"]},\
    {"build":"486794","date":"2026-12-04T20:31:00+00:00","commit":"b","notes":["Fade the voice screen's location row in when voice comes up late"]},\
    {"build":"486619","date":"2026-12-03T22:10:00+00:00","commit":"c","notes":[]}]}
    """

    func testWhatsNewListsBuildsNewestFirstAndMarksThisOne() {
        for theme in ["dracula", "voicemuxLight"] {
            app.terminate()
            app.launchEnvironment = [
                "VOICEMUX_UI_TESTING": "1",
                "VOICEMUX_UI_TEST_THEME": theme,
                "VOICEMUX_UI_TEST_CHANGELOG": Self.fixture,
                "VOICEMUX_UI_TEST_CHANGELOG_BUILD": "486794",
            ]
            app.launch()
            openWhatsNew()
            XCTAssertTrue(app.descendants(matching: .any)["changelog.list"].waitForExistence(timeout: 5))
            let newest = app.descendants(matching: .any)["changelog.build.486900"]
            let running = app.descendants(matching: .any)["changelog.build.486794"]
            XCTAssertTrue(newest.exists && running.exists)
            XCTAssertLessThan(newest.frame.minY, running.frame.minY, "not newest first")
            // iOS 18 gives the mark in capitals ("THIS BUILD").
            XCTAssertTrue(running.label.localizedCaseInsensitiveContains("This build"), running.label)
            XCTAssertFalse(newest.label.localizedCaseInsensitiveContains("This build"), newest.label)
            XCTAssertTrue(app.staticTexts["Add What's New to Settings"].exists)
            attach(name: "whats-new", theme: theme)
        }
    }

    func testABuildWithoutAChangelogSaysWhy() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_THEME": "dracula"]
        app.launch()
        openWhatsNew()
        XCTAssertTrue(app.staticTexts["Changelog is generated for TestFlight builds."].waitForExistence(timeout: 5))
        attach(name: "whats-new-empty", theme: "dracula")
    }

    private func openWhatsNew() {
        let settingsButton = app.buttons["library.settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5))
        settingsButton.tap()
        let link = app.buttons["settings.changelog"]
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 3))
        // Hittable isn't enough: the row counts as hittable while its middle is still under the screen's bottom
        // edge, where the tap lands and opens nothing. It has to be whole on screen, clear of the home indicator.
        let bottom = app.windows.firstMatch.frame.maxY - 34
        XCTAssertTrue(scrollSettings { link.exists && link.isHittable && link.frame.maxY <= bottom }, "\(link.frame)")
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
