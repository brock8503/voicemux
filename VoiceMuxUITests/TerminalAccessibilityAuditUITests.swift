import XCTest

/// The terminal's decorative layers (its edge fades and the home-indicator inset reader) stay out of VoiceOver:
/// the accessibility audit finds no element there without a description.
final class TerminalAccessibilityAuditUITests: VoiceMuxUITestCase {
    @MainActor
    func testTheTerminalHasNoUnnamedElements() throws {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitForExistence(timeout: 10), "no terminal")

        var unnamed: [CGRect] = []
        try app.performAccessibilityAudit(for: .sufficientElementDescription) { issue in
            if let element = issue.element, element.identifier.isEmpty, element.label.isEmpty {
                unnamed.append(element.frame)
            }
            return true
        }
        XCTAssertEqual(unnamed, [], "the audit finds unnamed elements on the terminal at \(unnamed)")
    }
}
