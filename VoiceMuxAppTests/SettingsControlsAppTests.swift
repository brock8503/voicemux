import UIKit
import XCTest
@testable import VoiceMux

/// Settings pushes Shortcuts with collection controls and without a separate Close button.
@MainActor
final class SettingsControlsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testSettingsOpenShortcutCollections() {
        AppHarness.launch([:])
        SettingsFormAppSupport.openFromHome(timeout: 5)
        let key = "settings.shortcuts"
        guard let link = AXDriver.scroll("settings.form", untilFinds: key) else { return XCTFail("no Shortcuts row") }
        AXDriver.scrollToVisible(link)
        guard let row = AXDriver.waitForSettled(key, timeout: 5), let form = AXDriver.find("settings.form") else {
            return XCTFail("no Shortcuts row")
        }
        XCTAssertTrue(Sched2.isButton(row), "Shortcuts isn't a button")
        XCTAssertTrue(form.accessibilityFrame.contains(row.accessibilityFrame), "Shortcuts only partly visible")
        XCTAssertTrue(TouchDriver.tap(key))

        XCTAssertNotNil(AXDriver.navigationBar("Shortcuts", timeout: 2), "Shortcuts didn't open")
        let found = AppHarness.spin(timeout: 2) {
            AXDriver.findAllByLabel { $0 == "Collections" }.contains { $0.accessibilityTraits.contains(.staticText) }
        }
        XCTAssertTrue(found, "no Collections heading")
        _ = Sched2.button("Edit")
        _ = Sched2.button("Add Collection")
        XCTAssertFalse(AXDriver.navigationBar("Shortcuts", has: "Close Shortcuts"))
        XCTAssertNil(AXDriver.find("Close Shortcuts"))
        AppHarness.attachScreenshot("settings-shortcuts-shared-chrome", to: self)
    }
}
