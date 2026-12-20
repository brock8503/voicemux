import UIKit
import XCTest
@testable import VoiceMux

/// Settings pages opened from Home (replaces ToolbarProfileRowsUITests, proven by mutation).
@MainActor
final class SettingsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// Toolbar & Composer's Apps rows read their app to VoiceOver, with or without a count beside it.
    func testEachAppRowReadsItsTitle() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        // Home's gear is a toolbar item, which accessibility's activation doesn't press: a real touch.
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")

        let row = AXDriver.scroll("settings.form", untilFinds: "settings.toolbar-keys")
        XCTAssertNotNil(row, "Toolbar & Composer isn't in Settings")
        XCTAssertTrue(AXDriver.tap("settings.toolbar-keys"))
        XCTAssertNotNil(AXDriver.waitFor("settings.toolbar-keys.form", timeout: 3), "Toolbar & Composer didn't open")
        AppHarness.attachScreenshot("apps-rows", to: self)

        for (identifier, title) in [("default", "Default"), ("all", "All apps")] {
            let key = "settings.inputs.profile.\(identifier)"
            guard let profile = AXDriver.scroll("settings.toolbar-keys.form", untilFinds: key) else {
                XCTFail("no \(identifier) row")
                continue
            }
            let label = profile.accessibilityLabel ?? AXDriver.labels(inside: profile).joined(separator: ", ")
            XCTAssertTrue(label.hasPrefix(title), "the \(identifier) row reads \"\(label)\"")
        }
    }
}
