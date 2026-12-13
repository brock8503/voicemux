import XCTest

/// The terminal's decorative layers (its edge fades and the home-indicator inset reader) stay out of VoiceOver:
/// the accessibility audit finds no element there without a description, upright or on its side.
final class TerminalAccessibilityAuditUITests: VoiceMuxUITestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    @MainActor
    func testTheTerminalHasNoUnnamedElements() throws {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitToExist(timeout: 10), "no terminal")

        let unnamed = try unnamedAuditIssues(for: .sufficientElementDescription)
        XCTAssertEqual(unnamed, [], "the audit finds unnamed elements on the terminal at \(unnamed)")
    }

    /// On its side the edge fades are thin full-width strips, which the audit also called too small to hit.
    @MainActor
    func testTheTerminalOnItsSideHasNoUnnamedElements() throws {
        launchSeededSimulatorTerminal()
        XCTAssertTrue(app.otherElements["terminal.screen"].firstMatch.waitToExist(timeout: 10), "no terminal")
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let turned = NSPredicate { _, _ in window.frame.width > window.frame.height }
        let wait = XCTNSPredicateExpectation(predicate: turned, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 5), .completed, "the app didn't turn on its side")

        let unnamed = try unnamedAuditIssues(for: [.sufficientElementDescription, .hitRegion])
        XCTAssertEqual(unnamed, [], "the audit finds unnamed elements on the terminal on its side at \(unnamed)")
    }

    /// The frames of the elements with neither an identifier nor a label that the audit flags.
    @MainActor
    private func unnamedAuditIssues(for types: XCUIAccessibilityAuditType) throws -> [CGRect] {
        var unnamed: [CGRect] = []
        try app.performAccessibilityAudit(for: types) { issue in
            if let element = issue.element, element.identifier.isEmpty, element.label.isEmpty {
                unnamed.append(element.frame)
            }
            return true
        }
        return unnamed
    }
}
