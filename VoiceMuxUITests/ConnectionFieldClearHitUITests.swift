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

extension ConnectionFieldClearHitUITests {
    /// Clear's bigger target takes no more taps left of its glyph than the bare glyph does: a tap in the text
    /// near its end, to place the cursor there, stays the field's and keeps the text.
    func testATapJustLeftOfClearKeepsTheText() {
        launchSimulatorApp()
        let add = app.buttons["library.empty.add-server"]
        XCTAssertTrue(add.waitToExist(timeout: 10))
        add.tap()
        let host = app.textFields["connection.host"]
        XCTAssertTrue(host.waitToExist(timeout: 10), "no host field")
        host.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "no keyboard")
        host.typeText("example.com")
        XCTAssertTrue(app.buttons["connection.host.clear"].waitToExist(timeout: 3), "no Clear while typing")
        // The host's frame ends where Clear's 20 pt glyph does. iOS widens a small button's hit area, so even the
        // bare glyph takes taps up to 32 pt in; from 36 pt in they are the field's. 42 pt in is the text's.
        let frame = host.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.maxX - 42, dy: frame.midY))
            .tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(host.value as? String, "example.com", "a tap left of Clear changed the host")
    }
}

/// The audit's handler is Sendable; it fills this from the main thread the test runs on.
private final class SmallClearButtons: @unchecked Sendable {
    var found: [String] = []
}
