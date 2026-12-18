import XCTest

/// At the largest text sizes the drawer's composer stops growing before it reaches the keyboard: its text scrolls
/// inside, and Send stays above the keys. Six lines of AX XXXL text ran the bar's Send and mic under the keyboard.
final class AgentComposerLargeTextKeyboardUITests: AgentUITestCase {
    private static let long = "and then run the focused tests on the simulator before the build goes out tonight"

    func testSendStaysAboveTheKeyboardAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchWithAgentScript("echo")
        openAgentDrawer()
        typeAndCheckSend()
    }

    /// Under the set-up banner, which keeps its height, the text keeps one line and scrolls.
    func testSendStaysAboveTheKeyboardUnderTheSetUpBannerAtTheLargestTextSize() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        launchSeededSimulatorTerminal(attachesTmux: false)
        let dock = app.buttons["agent.dock"]
        XCTAssertTrue(dock.waitToExist(timeout: 10))
        dock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["agent.setup"].firstMatch.waitToExist(timeout: 5))
        typeAndCheckSend()
    }

    private func typeAndCheckSend() {
        let field = app.textViews["agent.composer.field"]
        XCTAssertTrue(field.waitToExist(timeout: 5))
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitToExist(timeout: 5))
        field.typeTextKeepingFirstKey(Self.long)

        let send = app.buttons["agent.composer.send"]
        let composer = app.descendants(matching: .any)["agent.composer"].firstMatch
        XCTAssertTrue(composer.waitToSettle(), "the composer didn't settle")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "typed"
        shot.lifetime = .keepAlways
        add(shot)
        let frames = "composer \(composer.frame) send \(send.frame) keyboard \(keyboard.frame)"
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 1, "Send is under the keyboard: \(frames)")
        XCTAssertTrue(send.isHittable, "Send can't be tapped: \(frames)")
        XCTAssertEqual(field.value as? String, Self.long, "the text was cut")
    }
}
