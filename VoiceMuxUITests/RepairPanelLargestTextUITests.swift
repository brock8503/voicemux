import XCTest

/// At the largest text size the terminal's repair panel wraps its title instead of cutting it short, and its
/// message grows with the text size; at the standard size the title keeps one line and the message its body size.
/// Each state's screenshot is attached.
final class RepairPanelLargestTextUITests: VoiceMuxUITestCase {
    private static let title = "Can’t reach the server"
    private static let largest = "UICTContentSizeCategoryAccessibilityXXXL"
    private static let buttons = ["Try Again", "Edit Server", "Open Settings"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    @MainActor
    func testTheRepairPanelWrapsItsTitleAndGrowsItsMessageAtTheLargestTextSize() {
        let largest = panelText(size: Self.largest, tag: "ax5")
        let standard = panelText(size: "UICTContentSizeCategoryL", tag: "standard")
        guard let largest, let standard else { return }

        // One line of the title at the largest size is 59 pt tall; cut short, it stays one line.
        XCTAssertGreaterThan(largest.title.height, 59 * 1.5, "the title stayed on one line at \(largest.title)")
        XCTAssertGreaterThan(
            largest.message.height, standard.message.height * 1.5,
            "the message didn't grow: \(largest.message) at the largest size, \(standard.message) at the standard"
        )
        XCTAssertLessThan(standard.title.height, 30, "the title took more than one line at \(standard.title)")
        // Title (title3) and message (body) both follow the terminal-matched scale, so a message line is 17/20 of
        // the title's one line, and the message is a whole number of those lines however long it is. Footnote's
        // smaller lines (13/20) land between whole numbers.
        let line = standard.title.height * 17 / 20
        let lines = max((standard.message.height / line).rounded(), 1)
        XCTAssertEqual(
            standard.message.height, lines * line, accuracy: line * 0.2,
            "the message isn't body-sized at the standard size: \(standard.message), title \(standard.title)"
        )
    }

    /// The longest message, for a server on the home network, still leaves every button on screen and hittable at
    /// the largest text size, upright and on its side.
    @MainActor
    func testTheLongestRepairPanelKeepsItsButtonsOnScreenAtTheLargestTextSize() {
        for landscape in [false, true] {
            let tag = landscape ? "local-ax5-landscape" : "local-ax5-portrait"
            XCUIDevice.shared.orientation = .portrait
            _ = panelText(size: Self.largest, tag: tag, host: "192.168.1.20", landscape: landscape)
            for title in Self.buttons {
                let button = app.buttons[title].firstMatch
                XCTAssertTrue(button.exists, "\(tag): no \(title)")
                XCTAssertTrue(becomesHittable(button, tag: tag), "\(tag): \(title) at \(button.frame) isn't hittable")
                XCTAssertTrue(app.frame.contains(button.frame), "\(tag): \(title) at \(button.frame) in \(app.frame)")
            }
            if landscape { assertTheMessageScrollsBesideTheButtons(tag: tag) }
        }
    }

    /// Whether the button can be hit within a few seconds. Late in a long run XCUI's hit test can lag a settled
    /// panel. If it never can, SpringBoard's tree is attached, since nothing in the app's own tree covers it.
    @MainActor
    private func becomesHittable(_ button: XCUIElement, tag: String) -> Bool {
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: button)
        if XCTWaiter().wait(for: [hittable], timeout: 3) == .completed { return true }
        let tree = XCTAttachment(string: XCUIApplication(bundleIdentifier: "com.apple.springboard").debugDescription)
        tree.name = "springboard-\(tag)"
        tree.lifetime = .keepAlways
        add(tree)
        return false
    }

    /// On its side the text doesn't fit above the buttons: it scrolls beside them, clear of every one, and dragged
    /// up, its last line comes into view.
    @MainActor
    private func assertTheMessageScrollsBesideTheButtons(tag: String) {
        let message = app.staticTexts.matching(identifier: "terminal.status.failed")
            .matching(NSPredicate(format: "label BEGINSWITH 'Check'")).firstMatch
        let scroll = app.scrollViews.containing(.staticText, identifier: "terminal.status.failed").firstMatch
        XCTAssertTrue(scroll.exists, "\(tag): the text doesn't scroll")
        let room = scroll.frame
        XCTAssertGreaterThanOrEqual(room.height, 80, "\(tag): the text has no room at \(room)")
        for title in Self.buttons {
            let button = app.buttons[title].firstMatch.frame
            XCTAssertFalse(room.intersects(button), "\(tag): the text at \(room) runs under \(title) at \(button)")
        }
        // Before any drag the message has begun: its first line (about 50 pt at this size) is in view, not wholly
        // below a title that fills the room.
        XCTAssertLessThanOrEqual(
            message.frame.minY + 40, room.maxY,
            "\(tag): the message at \(message.frame) starts below the text's room \(room)"
        )
        // Drags by coordinates: a swipe may not scroll on its side.
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<8 where message.frame.maxY > room.maxY {
            origin.withOffset(CGVector(dx: room.midX, dy: room.maxY - 8))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: room.midX, dy: room.minY + 8)))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "repair-panel-\(tag)-scrolled"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(
            room.contains(CGPoint(x: message.frame.midX, y: message.frame.maxY - 1)),
            "\(tag): the message's last line at \(message.frame) isn't in view in \(room)"
        )
    }

    /// The panel's title and message frames for a server that can't be reached, at the given text size.
    @MainActor
    private func panelText(
        size: String, tag: String, host: String = "example.com", landscape: Bool = false
    ) -> (title: CGRect, message: CGRect)? {
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = "dracula"
        app.launchEnvironment["VOICEMUX_DEBUG_SERVER_HOST"] = host
        app.launchEnvironment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        app.launch()
        let session = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(session.waitToExist(timeout: 5), "\(tag): no saved session")
        session.tap()
        let texts = app.staticTexts.matching(identifier: "terminal.status.failed")
        XCTAssertTrue(texts.firstMatch.waitToExist(timeout: 10), "\(tag): no repair panel")
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            let window = app.windows.firstMatch
            let turned = NSPredicate { _, _ in window.frame.width > window.frame.height }
            let wait = XCTNSPredicateExpectation(predicate: turned, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 5), .completed, "\(tag): the app didn't turn")
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "repair-panel-\(tag)"
        shot.lifetime = .keepAlways
        add(shot)

        let shown = texts.allElementsBoundByIndex
        guard let title = shown.first(where: { $0.label == Self.title }),
              let message = shown.first(where: { $0.label.hasPrefix("Check") }) else {
            XCTFail("\(tag): the panel showed \(shown.map(\.label))")
            return nil
        }
        return (title.frame, message.frame)
    }
}
