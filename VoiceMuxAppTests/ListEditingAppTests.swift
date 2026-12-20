import UIKit
import XCTest
@testable import VoiceMux

/// Adding to and deleting from lists (the controls audit's D11 and D12): every list adds from a "+ Add" row inside
/// it, every delete swipe is the system's red, and a full swipe never disconnects a session. Swipes and the
/// toolbar key's long press are touches; colours are read from the window as drawn.
@MainActor
final class ListEditingAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testShortcutsAddFromTheList() {
        AppHarness.launchSeededSimulatorTerminal()
        openShortcutsSettings()

        XCTAssertFalse(navigationBarHas("Shortcuts", "Add Collection"), "toolbar plus")
        XCTAssertNotNil(AXDriver.waitFor("shortcuts.collections.add", timeout: 2), "no Add Collection row")

        XCTAssertTrue(TouchDriver.tap("Shell"))
        XCTAssertNotNil(waitForNavigationBar("Shell"), "Shell didn't open")
        XCTAssertFalse(navigationBarHas("Shell", "Add Shortcut"), "toolbar plus")
        guard let addShortcut = AXDriver.waitFor("shortcuts.shortcuts.add", timeout: 2) else {
            return XCTFail("no Add Shortcut row")
        }
        AXDriver.scrollToVisible(addShortcut)
        assertOneInk(addShortcut)
        XCTAssertTrue(AXDriver.tap("shortcuts.shortcuts.add"))
        XCTAssertNotNil(waitForNavigationBar("New Shortcut"), "Add Shortcut didn't open New Shortcut")
    }

    func testAFullSwipeOnASessionDoesNotDisconnect() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        // The same gesture on a row that allows a full swipe runs its first action, so it is a full swipe.
        XCTAssertTrue(fullSwipeLeft("library.session.resume"))
        guard let editSession = waitForNavigationBar("Edit Session") else {
            return XCTFail("the gesture isn't a full swipe")
        }
        // Closed with a touch on the dimmed page above the sheet, as a finger closes it.
        let sheetTop = editSession.convert(editSession.bounds, to: nil).minY
        TouchDriver.tap(at: CGPoint(x: editSession.bounds.midX, y: sheetTop / 2))
        XCTAssertTrue(
            AppHarness.spin(timeout: 5) { navigationBar("Edit Session") == nil }, "Edit Session stayed open"
        )
        XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 3))
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "the terminal never opened")
        XCTAssertTrue(AXDriver.tap("terminal.navigation"))
        XCTAssertTrue(AXDriver.tap("terminal.navigation.home", timeout: 3), "no Home button")
        XCTAssertNotNil(AXDriver.waitForSettled("library.active-session.show", timeout: 5))

        XCTAssertTrue(fullSwipeLeft("library.active-session.show"))

        AppHarness.spin(timeout: 1.5)
        XCTAssertNotNil(AXDriver.find("library.active-session.show"), "a full swipe disconnected the session")
        XCTAssertNotNil(AXDriver.waitFor("library.active-session.disconnect", timeout: 2), "no Disconnect")
        AppHarness.attachScreenshot("full-swipe-session", to: self)
    }

    func testEveryDeleteSwipeIsRed() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)

        XCTAssertTrue(TouchDriver.swipe("library.server.row", from: 0.9, to: 0.5))
        assertRed("server")
        XCTAssertTrue(TouchDriver.swipe("library.server.row", from: 0.2, to: 0.9))
        XCTAssertTrue(AXDriver.waitForAbsence("Delete", timeout: 3), "the server's swipe stayed open")

        XCTAssertTrue(TouchDriver.swipe("library.session.resume", from: 0.9, to: 0.5))
        assertRed("recent session")
        XCTAssertTrue(TouchDriver.swipe("library.session.resume", from: 0.2, to: 0.9))
        XCTAssertTrue(AXDriver.waitForAbsence("Delete", timeout: 3), "the recent session's swipe stayed open")

        XCTAssertTrue(AXDriver.tap("library.session.resume"))
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "the terminal never opened")
        openShortcutsSettings()
        XCTAssertTrue(TouchDriver.tap("Shell"))
        guard let interrupt = AXDriver.waitForSettled("^C", timeout: 2) else { return XCTFail("no ^C shortcut") }
        let row = interrupt.accessibilityFrame
        let width = AppHarness.root?.bounds.width ?? 400
        TouchDriver.drag(from: CGPoint(x: width * 0.9, y: row.midY), to: CGPoint(x: width * 0.5, y: row.midY))
        AppHarness.spin(timeout: 0.4)
        assertRed("shortcut")
    }

    // MARK: - Helpers

    private func openShortcutsSettings(line: UInt = #line) {
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), line: line)
        XCTAssertTrue(TouchDriver.longPress("terminal.toolbar-key.0", duration: 1.2), line: line)
        XCTAssertTrue(TouchDriver.tap("terminal.shortcuts.settings", timeout: 2), line: line)
        XCTAssertNotNil(waitForNavigationBar("Shortcuts"), "Shortcuts didn't open", line: line)
    }

    /// A drag from the row's trailing edge past its leading one, fast: the system's full swipe.
    private func fullSwipeLeft(_ key: String) -> Bool {
        TouchDriver.swipe(key, from: 0.95, to: -0.2, steps: 4, stepDelay: 0.01)
    }

    private func navigationBar(_ title: String) -> UINavigationBar? {
        AXDriver.findAll { $0 == title }.lazy.compactMap { $0 as? UINavigationBar }.first
    }

    private func waitForNavigationBar(_ title: String, timeout: TimeInterval = 3) -> UINavigationBar? {
        var bar: UINavigationBar?
        AppHarness.spin(timeout: timeout) { bar = navigationBar(title); return bar != nil }
        return bar
    }

    private func navigationBarHas(_ title: String, _ label: String) -> Bool {
        guard let bar = navigationBar(title) else { return false }
        return AXDriver.labels(inside: bar).contains(label)
    }

    /// The row's plus and its title in one ink, the accent: a List button's title otherwise takes the system blue.
    private func assertOneInk(_ row: NSObject, line: UInt = #line) {
        AppHarness.spin(timeout: 0.6)
        AppHarness.attachScreenshot("add-row", to: self)
        let frame = row.accessibilityFrame
        let plus = CGRect(x: frame.minX, y: frame.minY, width: frame.width * 0.14, height: frame.height)
        let title = CGRect(
            x: frame.minX + frame.width * 0.16, y: frame.minY, width: frame.width * 0.5, height: frame.height
        )
        guard let image = AppHarness.screenshot(),
              let plusInk = ScreenshotPixels(image, region: plus)?.ink(),
              let titleInk = ScreenshotPixels(image, region: title)?.ink()
        else { return XCTFail("no ink in the Add row at \(frame)", line: line) }
        XCTAssertLessThanOrEqual(
            Self.deltaE(plusInk, titleInk), 15, "the title is \(titleInk), the plus \(plusInk)", line: line
        )
    }

    /// The Delete button's fill (under its glyph) is within ΔE 10 of the system's red, light or dark.
    private func assertRed(_ what: String, line: UInt = #line) {
        guard let button = AXDriver.waitForSettled("Delete", timeout: 2) else {
            return XCTFail("\(what): no Delete", line: line)
        }
        AppHarness.spin(timeout: 0.6)
        AppHarness.attachScreenshot("delete-\(what)", to: self)
        let frame = button.accessibilityFrame
        guard let image = AppHarness.screenshot(), let fill = ScreenshotPixels(image, region: frame)?.mostCommonColor
        else { return XCTFail("\(what): no pixels at \(frame)", line: line) }
        let reds = [[255, 59, 48], [255, 69, 58]]
        let distance = reds.map { Self.deltaE(fill, $0) }.min() ?? .infinity
        XCTAssertLessThanOrEqual(distance, 10, "\(what): Delete is \(fill), not the system red", line: line)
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
}
