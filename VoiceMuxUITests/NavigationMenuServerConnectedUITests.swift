import XCTest

/// The Servers level's connected server reads "Connected" as part of its row, not from its green dot: the dot is
/// 8 pt, too small a target for VoiceOver to stop on by itself.
final class NavigationMenuServerConnectedUITests: VoiceMuxUITestCase {
    func testTheConnectedServerSaysSoInItsRowNotInItsDot() throws {
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 10))
        app.buttons["terminal.navigation.title.session"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.new-session"].waitToExist(timeout: 3), "no Sessions level")
        app.buttons["terminal.navigation.back"].tap()
        XCTAssertTrue(app.buttons["terminal.navigation.add-server"].waitToExist(timeout: 3), "no Servers level")

        let server = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'terminal.navigation.server.' AND NOT identifier ENDSWITH '.connect'"
        )).firstMatch
        XCTAssertTrue(server.exists, "no server row")
        XCTAssertTrue(server.label.hasSuffix(", Connected"), "the row doesn't say Connected: \(server.label)")

        // The XCUI tree still lists elements hidden from VoiceOver, so ask the audit, which flagged the dot.
        let flagged = ConnectedDotIssues()
        try app.performAccessibilityAudit(for: .hitRegion) { issue in
            let element = issue.element
            if element?.label == "Connected" || element?.identifier == "Connected" { flagged.count += 1 }
            return true
        }
        XCTAssertEqual(flagged.count, 0, "the 8 pt dot is still its own element, too small to hit")
    }
}

/// The audit's handler is Sendable; it fills this from the main thread the test runs on.
private final class ConnectedDotIssues: @unchecked Sendable {
    var count = 0
}
