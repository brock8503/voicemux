import UIKit
import XCTest
@testable import VoiceMux

/// Setup's tmux plugin step when the fake server's install fails (`VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN=failed`), on the
/// seeded server (was SetupTmuxPluginUITests' testAFailedInstallKeepsThePageAndOffersTryAgain).
@MainActor
final class SetupTmuxPluginFailureAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// Install plugin, then Back Up and Install, fails: the page stays with Try Again, Not now and the reason.
    func testAFailedInstallKeepsThePageAndOffersTryAgain() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_SETUP_START"] = "tmuxPlugin"
        environment["VOICEMUX_UI_TEST_SETUP_TMUX_PLUGIN"] = "failed"
        AppHarness.launch(environment)
        XCTAssertNotNil(AXDriver.waitFor("setup.header", timeout: 10), "no wizard")

        XCTAssertTrue(waitForPrimary("Install plugin"), "primary read \(label("setup.primary"))")
        XCTAssertTrue(TouchDriver.tap("setup.primary"), "couldn't touch Install plugin")
        XCTAssertNotNil(AXDriver.alert(timeout: 3), "no confirmation")
        XCTAssertTrue(confirm("Back Up and Install"), "the confirmation didn't take the touch")

        XCTAssertTrue(waitForPrimary("Try Again"), "primary read \(label("setup.primary"))")
        XCTAssertNotNil(AXDriver.find("setup.header"), "the wizard left the page")
        guard let secondary = AXDriver.waitForSettled("setup.secondary", timeout: 3) else {
            return XCTFail("no secondary button")
        }
        XCTAssertTrue(secondary.accessibilityTraits.contains(.button), "not a button: \(secondary.accessibilityTraits)")
        XCTAssertEqual(secondary.accessibilityLabel, "Not now")
        let failure = label("setup.tmuxPlugin.failure")
        XCTAssertTrue(failure.contains("Your config is unchanged."), "read \(failure)")
    }

    /// Touches the confirmation's `title` button. iOS 26 draws the dialog as a popover over the button and can list
    /// its actions twice (the sheet's and the popover's): only a button copy whose frame has held still for two looks
    /// 0.1 s apart, as AXDriver.tapAlertAction settles one, and that the hit test at its centre reaches (so the touch
    /// can't land outside the popover and cancel it) is touched. The dialog must then go.
    private func confirm(_ title: String) -> Bool {
        // Accessibility frames don't move with the presentation's animation, and the dialog's actions take no touch
        // until it has ended.
        guard let alert = AXDriver.alert(timeout: 3) else { return false }
        let presented = AppHarness.spin(timeout: 3) { !alert.isBeingPresented && alert.transitionCoordinator == nil }
        XCTAssertTrue(presented, "the confirmation never finished appearing")
        var last: [CGRect] = []
        var reachable: [CGRect] = []
        let settled = AppHarness.spin(timeout: 3) {
            let copies = AXDriver.findAllByLabel { $0 == title }.filter { $0.accessibilityTraits.contains(.button) }
            let frames = copies.map(\.accessibilityFrame)
            defer { last = frames }
            reachable = copies.filter(AXDriver.isHittable).map(\.accessibilityFrame)
            return !frames.isEmpty && frames == last && !reachable.isEmpty
        }
        guard settled else {
            XCTFail("no settled \(title) button a touch reaches")
            return false
        }
        // The action view and its accessibility copy each take the touch at the same place; the first touch can
        // land before the dialog's action tracking is ready, so each reachable copy is touched until it goes.
        for frame in reachable {
            TouchDriver.longPress(at: CGPoint(x: frame.midX, y: frame.midY), duration: 0.2)
            if AppHarness.spin(timeout: 1.5, until: { AXDriver.alert(timeout: 0) == nil }) { return true }
        }
        return false
    }

    private func label(_ key: String) -> String {
        AXDriver.find(key)?.accessibilityLabel ?? ""
    }

    /// Waits for the primary button, a button, to read `title`, as it does once the fake answers.
    private func waitForPrimary(_ title: String) -> Bool {
        AppHarness.spin(timeout: 5) {
            guard let primary = AXDriver.find("setup.primary") else { return false }
            return primary.accessibilityTraits.contains(.button) && primary.accessibilityLabel == title
        }
    }
}
