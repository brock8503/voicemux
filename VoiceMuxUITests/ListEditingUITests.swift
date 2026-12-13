import XCTest

/// Adding to and deleting from lists (the controls audit's D11 and D12): every list adds from a "+ Add" row inside
/// it, every delete swipe is the system's red, and a full swipe never disconnects a session.
final class ListEditingUITests: VoiceMuxUITestCase {
    func testShortcutsAddFromTheList() {
        launchSeededSimulatorTerminal()
        openShortcutsSettings()

        XCTAssertFalse(app.navigationBars["Shortcuts"].buttons["Add Collection"].exists, "toolbar plus")
        let addCollection = app.buttons["shortcuts.collections.add"]
        XCTAssertTrue(addCollection.waitForExistence(timeout: 2), "no Add Collection row")

        app.cells.containing(.staticText, identifier: "Shell").firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Shell"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.navigationBars["Shell"].buttons["Add Shortcut"].exists, "toolbar plus")
        let addShortcut = app.buttons["shortcuts.shortcuts.add"]
        XCTAssertTrue(revealInList(addShortcut), "no Add Shortcut row")
        assertOneInk(addShortcut)
        addShortcut.tap()
        XCTAssertTrue(app.navigationBars["New Shortcut"].waitForExistence(timeout: 2))
    }

    func testAFullSwipeOnASessionDoesNotDisconnect() {
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()
        // The same gesture on a row that allows a full swipe runs its first action, so it is a full swipe.
        let recent = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        fullSwipeLeft(recent)
        XCTAssertTrue(app.navigationBars["Edit Session"].waitForExistence(timeout: 3), "the gesture isn't a full swipe")
        app.navigationBars["Edit Session"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
            withVelocity: XCUIGestureVelocity(900), thenHoldForDuration: 0
        )
        XCTAssertTrue(app.navigationBars["Edit Session"].waitForNonExistence(timeout: 5), "Edit Session stayed open")
        XCTAssertTrue(recent.waitForExistence(timeout: 3))
        recent.tap()
        XCTAssertTrue(app.descendants(matching: .any)["terminal.input.ready"].waitForExistence(timeout: 10))
        goHomeThroughMenu()
        let session = app.buttons["library.active-session.show"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 5))

        fullSwipeLeft(session)

        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(session.exists, "a full swipe disconnected the session")
        XCTAssertTrue(app.buttons["library.active-session.disconnect"].waitForExistence(timeout: 2), "no Disconnect")
        attachScreenshot(named: "full-swipe-session")
    }

    func testEveryDeleteSwipeIsRed() {
        app.launchEnvironment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        app.launchEnvironment.merge(Self.seededServerEnvironment, uniquingKeysWith: { _, new in new })
        app.launch()

        let server = app.descendants(matching: .any)["library.server.row"].firstMatch
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.swipeLeft()
        assertRed(app.buttons["Delete"].firstMatch, "server")
        server.swipeRight()
        XCTAssertTrue(app.buttons["Delete"].waitForNonExistence(timeout: 3), "the server's swipe stayed open")

        let workspace = app.descendants(matching: .any)["library.session.resume"].firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        workspace.swipeLeft()
        assertRed(app.buttons["Delete"].firstMatch, "recent session")
        workspace.swipeRight()

        workspace.tap()
        openShortcutsSettings()
        app.cells.containing(.staticText, identifier: "Shell").firstMatch.tap()
        let interrupt = app.cells.containing(.staticText, identifier: "^C").firstMatch
        XCTAssertTrue(interrupt.waitForExistence(timeout: 2))
        interrupt.swipeLeft()
        assertRed(app.buttons["Delete"].firstMatch, "shortcut")
    }

    // MARK: - Helpers

    private func openShortcutsSettings() {
        let control = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["terminal.input.ready"].waitForExistence(timeout: 10))
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let settings = app.buttons["terminal.shortcuts.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 2))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Shortcuts"].waitForExistence(timeout: 2))
    }

    private func revealInList(_ element: XCUIElement) -> Bool {
        for _ in 0..<6 {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }

    /// A drag from the row's trailing edge past its leading one, fast: the system's full swipe.
    private func fullSwipeLeft(_ row: XCUIElement) {
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: -0.2, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// The button's fill (under its glyph) is within ΔE 10 of the system's red, light or dark.
    /// The row's plus and its title in one ink, the accent: a List button's title otherwise takes the system blue.
    private func assertOneInk(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let image = app.screenshot().image
        attachScreenshot(named: "add-row")
        let frame = row.frame
        let plus = CGRect(x: frame.minX, y: frame.minY, width: frame.width * 0.14, height: frame.height)
        let title = CGRect(
            x: frame.minX + frame.width * 0.16, y: frame.minY, width: frame.width * 0.5, height: frame.height
        )
        guard let plusInk = ScreenshotPixels(image, region: plus)?.ink(),
              let titleInk = ScreenshotPixels(image, region: title)?.ink()
        else { return XCTFail("no ink in the Add row at \(frame)", file: file, line: line) }
        XCTAssertLessThanOrEqual(
            Self.deltaE(plusInk, titleInk), 15, "the title is \(titleInk), the plus \(plusInk)", file: file, line: line
        )
    }

    private func assertRed(_ button: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(button.waitForExistence(timeout: 2), "\(what): no Delete", file: file, line: line)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let shot = app.screenshot()
        attachScreenshot(named: "delete-\(what)")
        guard let fill = ScreenshotPixels(shot.image, region: button.frame)?.mostCommonColor else {
            return XCTFail("\(what): no pixels at \(button.frame)", file: file, line: line)
        }
        let reds = [[255, 59, 48], [255, 69, 58]]
        let distance = reds.map { Self.deltaE(fill, $0) }.min() ?? .infinity
        XCTAssertLessThanOrEqual(distance, 10, "\(what): Delete is \(fill), not the system red", file: file, line: line)
    }

    /// CIE76 ΔE between two sRGB colours (0 to 255 a channel).
    private static func deltaE(_ first: [Int], _ second: [Int]) -> Double {
        let lab1 = lab(first), lab2 = lab(second)
        return sqrt(zip(lab1, lab2).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
    }

    private static func lab(_ rgb: [Int]) -> [Double] {
        let linear = rgb.map { channel -> Double in
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let xyz = [
            (0.4124 * linear[0] + 0.3576 * linear[1] + 0.1805 * linear[2]) / 0.95047,
            0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2],
            (0.0193 * linear[0] + 0.1192 * linear[1] + 0.9505 * linear[2]) / 1.08883
        ].map { $0 > 0.008856 ? pow($0, 1.0 / 3) : 7.787 * $0 + 16.0 / 116 }
        return [116 * xyz[1] - 16, 500 * (xyz[0] - xyz[1]), 200 * (xyz[1] - xyz[2])]
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
