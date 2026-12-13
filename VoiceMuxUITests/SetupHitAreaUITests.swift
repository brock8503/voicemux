import XCTest

/// The wizard's small controls, Back and the text button under Continue, pass the accessibility audit's hit area
/// check. A navigation bar button is at most 36 points high on iOS 26, so the audit, not a fixed 44 by 44, is the
/// measure.
final class SetupHitAreaUITests: VoiceMuxUITestCase {
    func testBackAndSkipVoiceAreAFullTouchTarget() throws {
        app.launchEnvironment["VOICEMUX_UI_TEST_AGENT_STORE"] = "memory"
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP_START"] = "voice"
        launchSimulatorApp()
        XCTAssertTrue(app.staticTexts["setup.header"].waitForExistence(timeout: 10), "no wizard")
        XCTAssertTrue(app.buttons["setup.secondary"].waitForExistence(timeout: 3), "no Skip voice")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "voice-step"
        shot.lifetime = .keepAlways
        add(shot)

        let small = SmallControls()
        try app.performAccessibilityAudit(for: .hitRegion) { issue in
            let identifier = issue.element?.identifier ?? ""
            guard identifier.hasPrefix("setup.") else { return true }
            small.identifiers.append(identifier)
            return true
        }
        let ours = small.identifiers.filter { $0 == "setup.back" || $0 == "setup.secondary" }
        XCTAssertEqual(ours, [], "too small to touch: \(ours)")
    }
}

private final class SmallControls: @unchecked Sendable {
    var identifiers: [String] = []
}
