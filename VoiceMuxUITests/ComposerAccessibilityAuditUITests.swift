import XCTest

/// The open composer's layout probe (`terminal.composer.bounds`) reads as "Composer" to VoiceOver and the
/// accessibility audit, not as an element with no description.
final class ComposerAccessibilityAuditUITests: VoiceMuxUITestCase {
    @MainActor
    func testTheComposerProbeHasADescription() throws {
        launchSeededSimulatorTerminal(attachesTmux: false)
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let bounds = app.otherElements["terminal.composer.bounds"]
        XCTAssertTrue(bounds.waitForExistence(timeout: 3), "the composer didn't open")
        XCTAssertEqual(bounds.label, "Composer")

        var flagged: [String] = []
        try app.performAccessibilityAudit(for: .sufficientElementDescription) { issue in
            if let id = issue.element?.identifier, !id.isEmpty { flagged.append(id) }
            return true
        }
        XCTAssertFalse(flagged.contains("terminal.composer.bounds"), "the audit flags the composer probe: \(flagged)")
    }
}
