import UIKit
import XCTest
@testable import VoiceMux

/// The navigation menu over the terminal with its keyboard up, over the simulated tmux server through the real
/// controller (was VoiceMuxAppUITests' testTheNavigationMenuLeavesTheKeyboardUp).
@MainActor
final class KeyboardUpMenusAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    /// The navigation menu floats over the terminal's head, so the keyboard stays up under it and after it.
    func testTheNavigationMenuLeavesTheKeyboardUp() {
        AppHarness.launchSeededSimulatorTerminal()
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.screen", timeout: 5), "no terminal screen")
        TouchDriver.tap("terminal.screen")
        // The keyboard is up, as the UI test's keyboard query saw it: not that the toolbar rides it, which an earlier
        // test's Settings visit in this process can stop (the harness keeps the old safe area).
        XCTAssertNotNil(KeyboardDriver.waitForShown(), "no terminal keyboard before the menu")

        Sched2.button("terminal.navigation.title", timeout: 5)
        XCTAssertTrue(TouchDriver.tap("terminal.navigation.title", timeout: 5), "no window part in the title")
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.navigation.menu", timeout: 3), "the menu didn't open")
        // The first window's go to among the buttons, as the UI test's `app.buttons` query took it.
        let isConnect: (String) -> Bool = { $0.hasPrefix("terminal.navigation.window.") && $0.hasSuffix(".connect") }
        guard let connect = AXDriver.findAll(where: isConnect).first(where: Sched2.isButton) else {
            return XCTFail("no window to go to among the menu's buttons")
        }
        let frame = connect.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.navigation.menu", timeout: 3), "the menu stayed open")
        XCTAssertNotNil(KeyboardDriver.waitForShown(timeout: 3), "no terminal keyboard after the menu")
        XCTAssertTrue(
            Sched2.waitForTerminalFirstResponder(true), "the terminal lost the keyboard to the menu"
        )
    }
}
