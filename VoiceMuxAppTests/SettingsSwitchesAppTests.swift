import UIKit
import XCTest
@testable import VoiceMux

/// Settings' switches read their settings' defaults, and one turned on stays on when Settings opens again (was
/// VoiceMuxAppUITests' zoom, keep screen on and haptics tests). Settings opens from Home's toolbar, by touch.
@MainActor
final class SettingsSwitchesAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testFreshPhoneInstallShowsMultipaneZoomDefaultEnabled() {
        openSettings()
        // Below the fold on a smaller phone, where the form makes no row until it is scrolled to.
        guard let zoom = scrollSettings(to: "settings.zoom-multipane-windows-by-default") else {
            return XCTFail("no zoom switch")
        }
        XCTAssertEqual(zoom.accessibilityValue, "1")
    }

    /// Keep screen on starts off, and once turned on it stays on when Settings is opened again.
    func testKeepScreenOnIsOffByDefaultAndStaysOn() {
        openSettings()
        guard let keepScreenOn = scrollSettings(to: "settings.keep-screen-on") else {
            return XCTFail("no keep screen on switch")
        }
        XCTAssertEqual(keepScreenOn.accessibilityLabel, "Keep screen on")
        XCTAssertEqual(keepScreenOn.accessibilityValue, "0")
        XCTAssertTrue(AXDriver.tap("settings.keep-screen-on"))
        let turnedOn = AppHarness.spin(timeout: 2) {
            AXDriver.find("settings.keep-screen-on")?.accessibilityValue == "1"
        }
        XCTAssertTrue(turnedOn, "the switch didn't turn on")

        XCTAssertTrue(TouchDriver.tap("Home"), "no way back to Home")
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "Home didn't come back")
        openSettings(launching: false)
        let kept = scrollSettings(to: "settings.keep-screen-on")
        XCTAssertEqual(kept?.accessibilityValue, "1", "the setting didn't stay on")
    }

    func testSettingsShowHapticsSwitchesOnByDefault() {
        openSettings()
        guard let keys = scrollSettings(to: "settings.haptics.keys-and-buttons") else {
            return XCTFail("no keys and buttons switch")
        }
        XCTAssertEqual(AXDriver.find("settings.haptics.bells-and-agents")?.accessibilityValue, "1")
        XCTAssertEqual(keys.accessibilityValue, "1")
        AppHarness.attachScreenshot("settings-haptics", to: self)
    }

    private func openSettings(launching: Bool = true) {
        if launching { AppHarness.launch([:]) }
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")
    }

    /// Drags Settings' form up until `key`'s row is made and wholly on screen, as `scrollSettings` does.
    private func scrollSettings(to key: String, maxDrags: Int = 30) -> NSObject? {
        guard let window = AppHarness.root else { return nil }
        let bounds = window.bounds
        for _ in 0..<maxDrags {
            if let row = AXDriver.find(key), bounds.insetBy(dx: 0, dy: 34).contains(row.accessibilityFrame) {
                return row
            }
            TouchDriver.drag(
                from: CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.8),
                to: CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.3)
            )
            AppHarness.spin(timeout: 0.3)
        }
        return AXDriver.find(key)
    }
}
