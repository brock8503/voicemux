import UIKit
import XCTest
@testable import VoiceMux

/// Settings' "Speech model (experimental)": Apple's recogniser by default, and a pick that is kept (was
/// ComposerSpeechModelUITests' testTheSpeechModelRowOpensTheListAndKeepsAPick).
@MainActor
final class ComposerSpeechModelPickAppTests: XCTestCase {
    override func setUp() async throws {
        await MainActor.run { UserDefaults.standard.removeObject(forKey: ComposerSpeechModel.defaultsKey) }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.tearDown()
            UserDefaults.standard.removeObject(forKey: ComposerSpeechModel.defaultsKey)
        }
    }

    func testTheSpeechModelRowOpensTheListAndKeepsAPick() {
        AppHarness.launchSeededSimulatorTerminal()
        AppHarness.openSettingsFromTerminal()
        guard let row = reach("settings.speechModel") else { return XCTFail("no Speech model row") }
        XCTAssertTrue(row.accessibilityTraits.contains(.button), "the row isn't a button")
        AppHarness.attachScreenshot("settings row", to: self)
        XCTAssertTrue(label(of: row).contains("Now: Apple"), "row: \(label(of: row))")
        tap(row)

        let apple = "settings.speechModel.apple", withWords = "settings.speechModel.appleWithWords"
        XCTAssertNotNil(AXDriver.waitForSettled(withWords, timeout: 3), "the list didn't open")
        for key in [apple, withWords] {
            XCTAssertTrue(AXDriver.find(key)?.accessibilityTraits.contains(.button) == true, "\(key) isn't a button")
        }
        XCTAssertTrue(isSelected(apple), "Apple, the default, isn't picked")
        AppHarness.attachScreenshot("list, Apple", to: self)
        tap(AXDriver.find(withWords))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { self.isSelected(withWords) }, "the tap didn't pick it")
        XCTAssertFalse(isSelected(apple), "Apple is still picked too")
        AppHarness.attachScreenshot("list, with words", to: self)

        XCTAssertTrue(tapBack(from: "Speech Model"), "no Back on the Speech Model page")
        guard let back = AXDriver.waitForSettled("settings.speechModel", timeout: 3) else {
            return XCTFail("Back didn't return to Settings")
        }
        XCTAssertTrue(label(of: back).contains("Apple with terminal words"), "row: \(label(of: back))")
        tap(back)
        XCTAssertNotNil(AXDriver.waitForSettled(apple, timeout: 3), "the list didn't open again")
        XCTAssertTrue(isSelected(withWords), "the pick wasn't kept")

        // And back to Apple.
        tap(AXDriver.find(apple))
        XCTAssertTrue(AppHarness.spin(timeout: 2) { self.isSelected(apple) }, "a tap on Apple didn't pick it")
        XCTAssertFalse(isSelected(withWords), "with words is still picked too")
    }

    private func isSelected(_ key: String) -> Bool {
        AXDriver.find(key)?.accessibilityTraits.contains(.selected) == true
    }

    /// The row's label with its parts', as XCUITest's label of a link row reads.
    private func label(of element: NSObject) -> String {
        ([element.accessibilityLabel ?? ""] + AXDriver.labels(inside: element)).joined(separator: " ")
    }

    /// A finger on the middle of `element`, once nothing is moving.
    private func tap(_ element: NSObject?) {
        guard let element else { return XCTFail("nothing to tap") }
        AppHarness.waitForTransitions()
        let frame = element.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A finger on the leading button drawn inside the bar titled `title`: its Back.
    private func tapBack(from title: String) -> Bool {
        guard let bar = AXDriver.navigationBar(title, timeout: 3) else { return false }
        let barFrame = bar.accessibilityFrame
        func buttons(in view: UIView) -> [UIView] {
            let frame = view.accessibilityFrame
            let shown = view.isAccessibilityElement && view.accessibilityTraits.contains(.button)
                && frame.width > 0 && frame.height > 0 && barFrame.contains(frame)
            return (shown ? [view] : []) + view.subviews.filter { !$0.isHidden && $0.alpha > 0 }.flatMap(buttons(in:))
        }
        guard let back = buttons(in: bar).min(by: { $0.accessibilityFrame.minX < $1.accessibilityFrame.minX }),
              back.accessibilityFrame.midX < barFrame.midX else {
            return false
        }
        tap(back)
        return AppHarness.spin(timeout: 3) { AXDriver.navigationBar(title) == nil }
    }

    /// `key`'s element once the form has made it, scrolled whole on screen and hittable; nil otherwise.
    private func reach(_ key: String) -> NSObject? {
        guard let element = AXDriver.scroll("settings.form", untilFinds: key) else { return nil }
        AXDriver.scrollToVisible(element)
        guard let settled = AXDriver.waitForSettled(key, timeout: 2) else { return nil }
        XCTAssertTrue(AXDriver.isHittable(settled), "\(key) isn't hittable")
        return settled
    }
}
