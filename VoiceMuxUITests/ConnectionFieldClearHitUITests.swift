import XCTest

/// A server form field's Clear button, shown while the field is being typed in, is big enough to hit:
/// the accessibility audit finds no small hit area on it.
final class ConnectionFieldClearHitUITests: VoiceMuxUITestCase {
    func testTheHostFieldsClearButtonIsBigEnoughToHit() throws {
        launchSimulatorApp()
        let add = app.buttons["library.empty.add-server"]
        XCTAssertTrue(add.waitToExist(timeout: 10))
        add.tap()
        let host = app.textFields["connection.host"]
        XCTAssertTrue(host.waitToExist(timeout: 10), "no host field")
        host.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "no keyboard")
        host.typeText("example.com")
        let clear = app.buttons["connection.host.clear"]
        XCTAssertTrue(clear.waitToExist(timeout: 3), "no Clear while typing")

        let small = SmallClearButtons()
        try app.performAccessibilityAudit(for: .hitRegion) { issue in
            let identifier = issue.element?.identifier ?? ""
            if identifier.hasSuffix(".clear") { small.found.append("\(identifier) \(issue.element?.frame ?? .zero)") }
            return true
        }
        XCTAssertEqual(small.found, [], "Clear is too small to hit")
        clear.tap()
        XCTAssertFalse((host.value as? String ?? "").contains("example"), "Clear left \(host.value ?? "-")")
    }
}

/// The audit's handler is Sendable; it fills this from the main thread the test runs on.
private final class SmallClearButtons: @unchecked Sendable {
    var found: [String] = []
}
