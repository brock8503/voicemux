import XCTest

/// At the accessibility text sizes a switch sits under its title, so a long word in the title doesn't break
/// mid-word beside it; at the other sizes it stays at the row's trailing end.
final class SwitchStackUITests: VoiceMuxUITestCase {
    private func openSettings(contentSize: String?) -> XCUIElement {
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        launchSimulatorApp()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no Settings button")
        settings.tap()
        XCTAssertTrue(settingsForm.waitForExistence(timeout: 20), "Settings didn't open")
        let remember = app.switches["agent.settings.remember"]
        // Waits for the knob, the only part the tests measure. At the accessibility sizes the switch's element is
        // the whole row, its title and long description too, nearly a screen tall: only a narrow band of scroll
        // positions shows all of it, and the drags often stepped over that band.
        let knob = remember.switches.firstMatch
        let shown = { knob.exists && self.settingsForm.frame.contains(knob.frame) }
        XCTAssertTrue(
            scrollSettings(maxDrags: 60, until: shown) || scrollSettings(back: true, maxDrags: 60, until: shown),
            "no Remember conversations"
        )
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "remember-\(contentSize ?? "default")"
        shot.lifetime = .keepAlways
        add(shot)
        return remember
    }

    func testAtTheLargestSizesTheSwitchSitsUnderItsTitle() {
        let remember = openSettings(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let midX = app.windows.firstMatch.frame.midX
        XCTAssertLessThan(remember.switches.firstMatch.frame.midX, midX, "the switch isn't under its title")
        XCTAssertTrue(remember.label.hasPrefix("Remember conversations"), "the switch reads \"\(remember.label)\"")
    }

    func testAtTheDefaultSizeTheSwitchStaysTrailing() {
        let remember = openSettings(contentSize: nil)
        let midX = app.windows.firstMatch.frame.midX
        XCTAssertGreaterThan(remember.switches.firstMatch.frame.midX, midX, "the switch left the row's end")
        XCTAssertTrue(remember.label.hasPrefix("Remember conversations"), "the switch reads \"\(remember.label)\"")
    }
}
