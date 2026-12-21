import UIKit
import XCTest
@testable import VoiceMux

/// The first launch's Welcome page and its way out (was SetupWizardUITests'
/// testFirstLaunchShowsWelcomeAndISetItUpMyselfGoesHome).
@MainActor
final class SetupWizardFirstLaunchAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A first launch shows Welcome; a finger on "I'll set it up myself" closes the wizard on Home.
    func testFirstLaunchShowsWelcomeAndISetItUpMyselfGoesHome() {
        AppHarness.launch(["VOICEMUX_UI_TEST_SETUP": "firstLaunch"])
        XCTAssertNotNil(AXDriver.waitFor("setup.page.welcome", timeout: 10), "no Welcome page")
        let title = AXDriver.findAllByLabel { $0 == "Welcome to VoiceMux" }
        XCTAssertTrue(
            title.contains { !$0.accessibilityTraits.isDisjoint(with: [.staticText, .header]) },
            "the Welcome title isn't text: \(title.map(\.accessibilityTraits))"
        )

        guard let secondary = AXDriver.waitForSettled("setup.secondary", timeout: 5) else {
            return XCTFail("no secondary button")
        }
        XCTAssertTrue(secondary.accessibilityTraits.contains(.button), "not a button: \(secondary.accessibilityTraits)")
        XCTAssertEqual(secondary.accessibilityLabel, "I'll set it up myself")
        XCTAssertTrue(TouchDriver.tap("setup.secondary"), "couldn't touch the secondary button")

        XCTAssertTrue(AXDriver.waitForAbsence("setup.wizard", timeout: 5), "the wizard stayed up")
        guard let settings = AXDriver.waitForSettled("library.settings", timeout: 5) else {
            return XCTFail("not on Home")
        }
        // A toolbar button: the identifier is on its bar item host and on the button node inside it.
        let named = AXDriver.findAll { $0 == "library.settings" }
        XCTAssertTrue(named.contains { $0.accessibilityTraits.contains(.button) }, "Settings isn't a button")
        XCTAssertTrue(AXDriver.isHittable(settings), "Home's Settings is covered")
    }
}
