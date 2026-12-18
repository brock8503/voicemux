import XCTest

/// At the accessibility sizes a toast with an action puts the action under its text, so the text keeps the
/// toast's width and isn't cut ("Allow micr…" beside Open Settings at AX XXXL). Other sizes keep it beside.
final class ToastLargeTextUITests: VoiceMuxUITestCase {
    func testTheActionGoesUnderTheTextAtTheLargestTextSize() throws {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        let (text, action) = showMicrophoneDeniedToast(shot: "AX XXXL")
        XCTAssertGreaterThanOrEqual(action.frame.minY, text.frame.maxY - 1, "text \(text.frame) action \(action.frame)")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(action.frame), "action off screen: \(action.frame)")
        let clipped = ClippedToastText()
        try app.performAccessibilityAudit(for: .textClipped) { issue in
            guard let element = issue.element, element.identifier.hasPrefix("toast") else { return true }
            clipped.items.append("\(element.identifier) '\(element.label)'")
            return true
        }
        XCTAssertEqual(clipped.items, [], "the toast's text is clipped")
    }

    func testTheActionStaysBesideTheTextAtTheDefaultSize() {
        let (text, action) = showMicrophoneDeniedToast(shot: "default")
        XCTAssertGreaterThanOrEqual(action.frame.minX, text.frame.maxX - 1, "text \(text.frame) action \(action.frame)")
        XCTAssertLessThan(action.frame.minY, text.frame.maxY, "text \(text.frame) action \(action.frame)")
    }

    private func showMicrophoneDeniedToast(shot name: String) -> (XCUIElement, XCUIElement) {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_MIC_DENIED"] = "1"
        launchSeededSimulatorTerminal(attachesTmux: false)
        let toggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        let text = app.staticTexts["toast.text"]
        let action = app.buttons["toast.action"]
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertTrue(action.waitForExistence(timeout: 1))
        XCTAssertTrue(app.descendants(matching: .any)["toast"].firstMatch.waitToSettle(), "the toast didn't settle")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        return (text, action)
    }
}

/// Collects what the audit flags; the audit's handler isn't Sendable, so it can't append to a local array.
private final class ClippedToastText: @unchecked Sendable {
    var items: [String] = []
}
