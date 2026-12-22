import XCTest

/// Something that just failed and may work on another try shows as one toast at the top, and goes by itself. The
/// failed split's toast is ToastAppTests.
final class ToastUITests: VoiceMuxUITestCase {
    /// The toast's window takes touches only on the toast: a control beside it, under its row, still works while it
    /// shows.
    func testTouchesBesideTheToastReachTheControlsUnderIt() {
        app.launchEnvironment["VOICEMUX_UI_TESTING"] = "1"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETTINGS_SAVE_FAILS"] = "once"
        app.launch()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 5))
        settings.tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 3))
        let theme = app.descendants(matching: .any)["settings.theme"]
        let latte = theme.buttons["Latte"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(latte) }, "the theme picker isn't on screen")
        // The first change fails, which puts the toast up at the top, over the form.
        latte.tap()
        let toast = app.descendants(matching: .any)["toast"].firstMatch
        XCTAssertTrue(toast.waitToExist(timeout: 5), "no toast")

        let dracula = theme.buttons["Dracula"]
        let besideToast = CGPoint(x: dracula.frame.maxX - 8, y: dracula.frame.midY)
        XCTAssertFalse(toast.frame.contains(besideToast), "the toast covers all of Dracula: \(toast.frame)")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: besideToast.x, dy: besideToast.y)).tap()
        XCTAssertTrue(toast.exists, "the tap went to the toast's window and closed it")
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: dracula)
        XCTAssertEqual(
            XCTWaiter().wait(for: [selected], timeout: 3), .completed,
            "the tap beside the toast didn't reach the theme picker"
        )
    }
}
