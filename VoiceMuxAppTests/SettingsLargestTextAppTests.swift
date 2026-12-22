import UIKit
import XCTest
@testable import VoiceMux

/// Settings stays usable at an accessibility text size: a row below the setup rows at the top is reached by
/// dragging the form and takes a tap. Replaces VoiceMuxAppUITests' testSettingsUsableAtAccessibilityTextSize.
@MainActor
final class SettingsLargestTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testSettingsUsableAtAccessibilityTextSize() {
        AppHarness.launch([:], contentSize: .accessibilityExtraLarge)
        SettingsFormAppSupport.openFromHome(timeout: 2)
        // Below the setup rows at the top of Settings.
        let useDefault = "settings.use-default-font"
        let reached = SettingsFormAppSupport.scroll { SettingsFormAppSupport.isTappable(useDefault) }
        XCTAssertTrue(reached, "Use default size isn't reachable")
        _ = Sched2.switchValue(useDefault)
        XCTAssertTrue(SettingsFormAppSupport.row(useDefault).map(AXDriver.isHittable) ?? false,
                      "Use default size can't be tapped")
    }
}

/// Settings' form as the UI tests' settingsForm, scrollSettings and isTappableInSettings drive it, in process.
@MainActor
enum SettingsFormAppSupport {
    static let form = "settings.form"

    /// Opens Settings from Home's gear, a toolbar item, with a touch, and waits up to `timeout` for its form.
    static func openFromHome(timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "no Settings button",
                        file: file, line: line)
        XCTAssertTrue(Sched2.hasTrait("library.settings", .button), "Settings isn't a button", file: file, line: line)
        XCTAssertTrue(TouchDriver.tap("library.settings"), file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor(form, timeout: timeout), "Settings didn't open", file: file, line: line)
    }

    /// `key`'s row: of the elements with that identifier, the one accessibility reads (a menu's button rather than
    /// the row around it), else the first.
    static func row(_ key: String) -> NSObject? {
        AXDriver.findAll { $0 == key }.first { $0.isAccessibilityElement } ?? AXDriver.find(key)
    }

    /// Whether a tap on `key`'s row reaches it: whole on screen, clear of the home indicator's 34 points, and
    /// hittable, as isTappableInSettings asks.
    static func isTappable(_ key: String) -> Bool {
        guard let row = row(key), let window = AppHarness.root else { return false }
        let frame = window.convert(row.accessibilityFrame, from: nil)
        return frame.minY >= window.bounds.minY && frame.maxY <= window.bounds.maxY - 34 && AXDriver.isHittable(row)
    }

    /// Drags the form up until `reached` holds, as scrollSettings: each drag from the form's leading edge, 0.8 of its
    /// height to 0.3, giving up after `maxDrags` or once two drags in a row leave the form where it was.
    @discardableResult
    static func scroll(maxDrags: Int = 30, until reached: () -> Bool) -> Bool {
        var unmoved = 0
        for _ in 0..<maxDrags {
            if reached() { return true }
            guard let frame = AXDriver.find(form)?.accessibilityFrame else { return false }
            let before = offset
            let edge = frame.minX + frame.width * 0.03
            TouchDriver.drag(
                from: CGPoint(x: edge, y: frame.minY + frame.height * 0.8),
                to: CGPoint(x: edge, y: frame.minY + frame.height * 0.3)
            )
            AppHarness.spin(timeout: 0.3)
            unmoved = offset == before ? unmoved + 1 : 0
            if unmoved == 2 { break }
        }
        return reached()
    }

    /// Where the form's scroll view stands: the largest scroll view under the form's middle.
    private static var offset: CGPoint? {
        guard let window = AppHarness.root, let frame = AXDriver.find(form)?.accessibilityFrame else { return nil }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        var best: UIScrollView?
        func walk(_ view: UIView) {
            if view.isHidden { return }
            if let scroll = view as? UIScrollView, scroll.convert(scroll.bounds, to: nil).contains(middle),
               scroll.bounds.width * scroll.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) {
                best = scroll
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return best?.contentOffset
    }
}
