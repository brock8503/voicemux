import UIKit
import XCTest
@testable import VoiceMux

/// The drawer's orb is the agent bar's orb's size, at the default text size and the largest (was
/// AgentDrawerKeyboardUITests' testTheDrawersOrbIsTheToolbarsSize).
@MainActor
final class AgentDrawerOrbSizeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheDrawersOrbIsTheToolbarsSize() {
        for size in [nil, UIContentSizeCategory.accessibilityExtraExtraExtraLarge] {
            let place = "at \(size?.rawValue ?? "default")"
            AppHarness.launchSeededSimulatorTerminal(contentSize: size)
            guard let toolbarOrb = AXDriver.waitForSettled("agent.dock.voice", timeout: 5) else {
                return XCTFail("no orb on the agent bar \(place)")
            }
            XCTAssertTrue(toolbarOrb.accessibilityTraits.contains(.button), "the bar's orb isn't a button \(place)")
            let toolbarSize = toolbarOrb.accessibilityFrame.size

            XCTAssertTrue(TouchDriver.tap("agent.dock"), "no agent bar \(place)")
            guard AXDriver.waitFor("agent.drawer.voice", timeout: 3) != nil else {
                return XCTFail("the drawer has no orb \(place)")
            }
            AppHarness.waitForTransitions()
            guard let drawerOrb = AXDriver.waitForSettled("agent.drawer.voice", timeout: 3) else {
                return XCTFail("the drawer's orb didn't settle \(place)")
            }
            XCTAssertTrue(drawerOrb.accessibilityTraits.contains(.button), "the drawer's orb isn't a button \(place)")
            AppHarness.attachScreenshot("drawer-orb-\(size?.rawValue ?? "default")", to: self)
            // The sheet draws its content at 96% at half height, so the same button measures 4% smaller there.
            let drawerFrame = drawerOrb.accessibilityFrame
            let sizes = "\(place): \(drawerFrame) vs \(toolbarSize)"
            XCTAssertEqual(drawerFrame.width / toolbarSize.width, 1, accuracy: 0.05, sizes)
            XCTAssertEqual(drawerFrame.height / toolbarSize.height, 1, accuracy: 0.05, sizes)
            AppHarness.tearDown()
        }
    }
}
