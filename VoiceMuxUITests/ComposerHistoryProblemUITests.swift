import XCTest

/// Composer History says when it couldn't read the earlier history, at its top, with Try Again.
final class ComposerHistoryProblemUITests: VoiceMuxUITestCase {
    func testUnreadableEarlierHistoryShowsANoticeAtTheTop() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_COMPOSER_HISTORY"] = "unreadable"
        app.launch()
        app.buttons["library.settings"].tap()
        let link = app.buttons["settings.composer-history"]
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 5))
        XCTAssertTrue(scrollSettings { isTappableInSettings(link) }, "no Composer History row")
        link.tap()

        let notice = app.descendants(matching: .any)["composer-history.problem"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "no notice for the unreadable history")
        XCTAssertEqual(app.staticTexts["composer-history.problem.title"].label, "Couldn’t read your earlier history")
        let retry = app.buttons["composer-history.problem.retry"]
        XCTAssertTrue(retry.isHittable, "no Try Again")
        retry.tap()
        XCTAssertTrue(notice.exists, "a history that still doesn't read lost its notice")
        XCTAssertTrue(app.staticTexts["composer-history.empty"].exists, "the empty-history line went missing")
    }
}
