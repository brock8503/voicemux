import XCTest

/// The server form's fields for VoiceOver and taps: each stays where it is drawn once the keyboard has gone.
final class ConnectionFormAccessibilityUITests: VoiceMuxUITestCase {
    /// On iOS 18 a caption hidden from VoiceOver left the field's frame where the keyboard had pushed it: once the
    /// keyboard went, the field wasn't hittable and its frame lay over the row above.
    @MainActor
    func testAFieldStaysHittableOnceTheKeyboardHasGone() {
        openAddServer()
        // The name field takes the keyboard as the form opens, and it rises over Advanced: a tap on Advanced
        // while it rises is lost, so Advanced is looked for once the keyboard is up.
        XCTAssertTrue(app.keyboards.firstMatch.waitToSettle(timeout: 5), "the name field took no keyboard")
        let advanced = app.buttons["Advanced"]
        for _ in 0..<4 where !advanced.isHittable { app.swipeUp() }
        // The form is still sliding up, or scrolling after a swipe: a tap on the moving button doesn't open it.
        XCTAssertTrue(advanced.waitToSettle(), "Advanced kept moving")
        advanced.tap()
        let path = app.textFields["connection.tmux-executable"]
        XCTAssertTrue(path.waitToSettle(), "Advanced didn't open its path")
        path.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToExist(timeout: 5), "no keyboard for the path")
        path.typeText("~/bin/tmux")
        advanced.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitToDisappear(timeout: 5), "the keyboard stayed")
        XCTAssertTrue(path.waitToSettle(), "the path never came to rest")
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(path.frame), "the path's frame isn't on the screen: \(path.frame)")
        XCTAssertTrue(path.isHittable, "the path isn't hittable once the keyboard has gone: \(path.frame)")
    }

    @MainActor
    private func openAddServer() {
        launchSimulatorApp()
        XCTAssertTrue(app.buttons["library.empty.add-server"].waitToExist(timeout: 5), "no Add Server")
        app.buttons["library.empty.add-server"].tap()
        XCTAssertTrue(app.textFields["connection.name"].waitToExist(timeout: 2), "the form didn't open")
    }
}
