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
        turnOnItsSide()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        assertRoom(for: "setup.page.welcome", tag: "welcome")

        app.buttons["setup.primary"].tap()
        let server = app.descendants(matching: .any)["setup.page.server.connect"].firstMatch
        XCTAssertTrue(server.waitToExist(timeout: 5), "no server step")
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        assertRoom(for: "setup.page.server.connect", tag: "server")
    }

    /// Turns the simulator and waits for the page itself to turn. The window reports its turn at once, but the page
    /// turns later, and a turn that arrives while Welcome's cover is still coming in can be lost, leaving the page
    /// upright for good (mw2311, 3 of 5). It turns once the cover has settled, and if the page stays upright it turns
    /// back and tries once more. The page has turned once its button lies wider than tall in the turned screen's
    /// coordinates; upright, it reads as a tall strip (80 x 354) there.
    private func turnOnItsSide(file: StaticString = #filePath, line: UInt = #line) {
        let primary = app.buttons["setup.primary"]
        let window = app.windows.firstMatch
        // Both: until the window reports its turn, frames are upright, where the upright button is wider than tall too.
        let turned = NSPredicate { _, _ in
            window.frame.width > window.frame.height && primary.exists && primary.frame.width > primary.frame.height
        }
        waitForCoverToSettle(primary)
        // Works around a possible app bug (backlog 8e24175): a turn lost while Welcome's cover comes in. The retry
        // goes when that is fixed.
        for attempt in 1...2 {
            XCUIDevice.shared.orientation = .landscapeLeft
            let wait = XCTNSPredicateExpectation(predicate: turned, object: nil)
            if XCTWaiter().wait(for: [wait], timeout: 4) == .completed { return }
            let note = XCTAttachment(string: "the page stayed upright on try \(attempt): \(primary.frame)")
            note.name = "setup-landscape-retry"
            note.lifetime = .keepAlways
            add(note)
            XCUIDevice.shared.orientation = .portrait
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTFail("the page didn't turn: \(primary.frame)", file: file, line: line)
    }

    /// Waits until Welcome's button holds still, its cover in place: `waitToExist` answers as the cover starts in.
    private func waitForCoverToSettle(_ primary: XCUIElement) {
        var last = CGRect.null
        let settled = NSPredicate { _, _ in
            let now = primary.exists ? primary.frame : .null
            defer { last = now }
            return !now.isNull && now == last
        }
        let wait = XCTNSPredicateExpectation(predicate: settled, object: nil)
        _ = XCTWaiter().wait(for: [wait], timeout: 5)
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
