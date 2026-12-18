import XCTest

/// On its side at the largest text size, the setup wizard's buttons stand beside the page rather than under it, so
/// its text scrolls in the screen's whole height instead of a strip between the bar and the buttons.
final class SetupLandscapeLargestTextUITests: VoiceMuxUITestCase {
    /// The simulator keeps its turn into the next test.
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testWelcomeAndAStepScrollBesideTheirButtons() {
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["VOICEMUX_UI_TEST_SETUP"] = "firstLaunch"
        launchSimulatorApp()
        let welcome = app.descendants(matching: .any)["setup.page.welcome"].firstMatch
        XCTAssertTrue(welcome.waitToExist(timeout: 10), "no Welcome")
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let turned = NSPredicate { _, _ in window.frame.width > window.frame.height }
        let wait = XCTNSPredicateExpectation(predicate: turned, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 5), .completed, "the app didn't turn")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        assertRoom(for: "setup.page.welcome", tag: "welcome")

        app.buttons["setup.primary"].tap()
        let server = app.descendants(matching: .any)["setup.page.server.connect"].firstMatch
        XCTAssertTrue(server.waitToExist(timeout: 5), "no server step")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        assertRoom(for: "setup.page.server.connect", tag: "server")
    }

    private func assertRoom(for page: String, tag: String, file: StaticString = #filePath, line: UInt = #line) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "setup-landscape-\(tag)"
        shot.lifetime = .keepAlways
        add(shot)
        // Welcome's page is in the wizard's scroll view; the server step's page is a form, which scrolls itself.
        let element = app.descendants(matching: .any)[page].firstMatch
        let scroll = [
            element.elementType == .collectionView ? element : element.collectionViews.firstMatch,
            element.scrollViews.firstMatch,
            app.scrollViews.containing(.any, identifier: page).firstMatch
        ].first { $0.exists } ?? element
        XCTAssertTrue(scroll.exists, "\(tag): the page doesn't scroll", file: file, line: line)
        let room = scroll.frame
        // The landscape screen is 402 points high; under its bar about 300 are the page's to use.
        XCTAssertGreaterThanOrEqual(room.height, 200, "\(tag): the page has a strip of \(room)", file: file, line: line)
        let primary = app.buttons["setup.primary"].frame
        XCTAssertFalse(
            room.intersects(primary), "\(tag): the page at \(room) runs under \(primary)", file: file, line: line
        )
    }
}
