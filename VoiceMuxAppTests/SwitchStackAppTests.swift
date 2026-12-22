import UIKit
import XCTest
@testable import VoiceMux

/// At accessibility sizes the Remember conversations switch sits below its title. At the default size the switch
/// stays beside it at the trailing end of the row. Measure the switch itself, not its nearly screen-tall label.
@MainActor
final class SwitchStackAppTests: XCTestCase {
    private let key = "agent.settings.remember"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAtTheLargestSizesTheSwitchSitsUnderItsTitle() throws {
        let knob = try openSettings(contentSize: .accessibilityExtraExtraExtraLarge)
        let window = try XCTUnwrap(AppHarness.root)
        XCTAssertLessThan(knob.midX, window.accessibilityFrame.midX, "the switch isn't under its title")
    }

    func testAtTheDefaultSizeTheSwitchStaysTrailing() throws {
        let knob = try openSettings(contentSize: nil)
        let window = try XCTUnwrap(AppHarness.root)
        XCTAssertGreaterThan(knob.midX, window.accessibilityFrame.midX, "the switch left the row's end")
    }

    private func openSettings(contentSize: UIContentSizeCategory?) throws -> CGRect {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: contentSize)
        Sched2.openSettingsFromHome()
        let reached = AXDriver.scroll("settings.form", maxPages: 60) {
            guard let row = AXDriver.find(self.key) else { return false }
            return self.visibleKnob(in: row) != nil
        }
        XCTAssertTrue(reached, "no Remember conversations switch in Settings")
        let row = try XCTUnwrap(AXDriver.waitForSettled(key, timeout: 2))
        let knob = try XCTUnwrap(visibleKnob(in: row), "the switch isn't wholly in Settings")
        XCTAssertTrue(row is UISwitch || Sched2.hasTrait(key, .toggleButton), "the row isn't a switch")
        XCTAssertTrue(row.accessibilityLabel?.hasPrefix("Remember conversations") == true, "missing switch title")
        AppHarness.attachScreenshot("remember-\(contentSize?.rawValue ?? "default")", to: self)
        return knob
    }

    /// The SwiftUI toggle exposes its combined row in the AX tree and its knob as a UISwitch underneath.
    /// A neighbouring switch touching the row's edge or an offscreen copy must not supply its frame.
    private func visibleKnob(in row: NSObject) -> CGRect? {
        guard let window = AppHarness.root, let form = AXDriver.find("settings.form") else { return nil }
        let bounds = row.accessibilityFrame.insetBy(dx: -1, dy: -1)
        var matches: [CGRect] = []
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0 else { return }
            if let control = view as? UISwitch {
                let frame = UIAccessibility.convertToScreenCoordinates(control.bounds, in: control)
                if !frame.isEmpty, bounds.contains(frame), form.accessibilityFrame.contains(frame) {
                    matches.append(frame)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(window)
        return matches.count == 1 ? matches.first : nil
    }
}
