import UIKit
import XCTest
@testable import VoiceMux

/// Settings › About › What's New in a build without a changelog says why (was ChangelogUITests'
/// testABuildWithoutAChangelogSaysWhy).
@MainActor
final class ChangelogEmptyAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testABuildWithoutAChangelogSaysWhy() {
        AppHarness.launch(["VOICEMUX_UI_TEST_THEME": "dracula"])
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 20), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 20), "Settings didn't open")
        guard let link = AXDriver.scroll("settings.form", untilFinds: "settings.changelog") else {
            return XCTFail("no What's New row")
        }
        AXDriver.scrollToVisible(link)
        guard let settled = AXDriver.waitForSettled("settings.changelog", timeout: 2) else { return XCTFail("moved") }
        XCTAssertTrue(settled.accessibilityTraits.contains(.button), "the What's New row isn't a button")
        XCTAssertTrue(AXDriver.isHittable(settled), "the What's New row isn't hittable")
        XCTAssertTrue(TouchDriver.tap("settings.changelog"))

        let why = "Changelog is generated for TestFlight builds."
        let said = AppHarness.spin(timeout: 5) { !AXDriver.findAllByLabel { $0.contains(why) }.isEmpty }
        XCTAssertTrue(said, "What's New doesn't say why it's empty")
        AppHarness.attachScreenshot("whats-new-empty-dracula", to: self)
    }
}
