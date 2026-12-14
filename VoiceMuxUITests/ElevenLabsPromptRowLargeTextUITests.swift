import XCTest

/// Settings > ElevenLabs' Agent Prompt row at the largest text size, with no key saved: it says "Needs a key" whole,
/// under its title. The AX XXXL sweep (2026-12-14) found "Needs" under the title and "a key" dropped to the row's
/// leading edge.
@MainActor
final class ElevenLabsPromptRowLargeTextUITests: AgentUITestCase {
    func testThePromptRowSaysWhatItNeedsWholeUnderItsTitleAtTheLargestTextSize() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript("live-on-start", opensTerminal: false)
        app.buttons["library.settings"].tap()
        XCTAssertTrue(settingsForm.waitToExist(timeout: 5), "Settings didn't open")
        let row = app.buttons["elevenlabs.settings.prompt"]
        XCTAssertTrue(scrollSettings(maxDrags: 60) { isTappableInSettings(row) }, "Settings has no Agent Prompt row")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "prompt-row"
        shot.lifetime = .keepAlways
        add(shot)

        let title = row.staticTexts["Agent Prompt"].firstMatch
        let needs = row.staticTexts["Needs a key"].firstMatch
        XCTAssertTrue(title.exists, "the row has no Agent Prompt title")
        XCTAssertTrue(needs.exists, "the row doesn't say it needs a key")
        // The face is monospaced: eleven letters on one line are about five times as wide as tall; broken onto
        // two lines ("Needs" over "a key") they are about twice as wide.
        XCTAssertGreaterThan(needs.frame.width, needs.frame.height * 3.5, "Needs a key broke: \(needs.frame)")
        XCTAssertGreaterThanOrEqual(needs.frame.minY, title.frame.maxY - 1, "Needs a key isn't under the title")
        XCTAssertEqual(needs.frame.minX, title.frame.minX, accuracy: 1, "Needs a key isn't lined up with the title")
    }
}
