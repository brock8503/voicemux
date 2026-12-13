import XCTest

/// When the screen couldn't be taken as the report opened, its Screenshot section says so as a warning, rather
/// than "No screenshot." as after a Remove.
final class FeedbackSnapshotFailedUITests: VoiceMuxUITestCase {
    private static let shakeNotification = "io.github.brock8503.voicemux.debug.shake"

    @MainActor
    func testAFailedScreenshotShowsAWarningInTheScreenshotSection() {
        app.launchEnvironment = ["VOICEMUX_UI_TESTING": "1", "VOICEMUX_UI_TEST_FEEDBACK_SNAPSHOT": "fail"]
        app.launch()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 10), "Home never showed")
        shake()
        Thread.sleep(forTimeInterval: 0.5)
        shake()

        let sheet = app.descendants(matching: .any)["feedback.sheet"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "no report")
        let warning = app.descendants(matching: .any)["feedback.screenshot.failed"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 3), "no warning for the screenshot")
        XCTAssertEqual(warning.label, "Warning: Couldn’t take a screenshot. The report can go without one.")
        XCTAssertFalse(app.buttons["feedback.screenshot.markup"].exists, "Mark Up with no screenshot")
    }

    /// Stands in for shaking the phone: the app's DEBUG hook takes this as a shake on its key window.
    @MainActor
    private func shake() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.shakeNotification as CFString),
            nil, nil, true
        )
    }
}
