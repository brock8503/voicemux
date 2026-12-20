import UIKit
import XCTest
@testable import VoiceMux

/// The terminal's own controls around the screen: the key group and the composer's chips (was VoiceMuxAppUITests'
/// screen tests of them).
@MainActor
final class TerminalChromeAppTests: XCTestCase {
    private static let twoPagesOfToolbarKeys =
        "control,escape,tab,enter,home,pageDown,shiftTab,shift,alt,enter,home,pageUp"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testToolbarKeyGroupStretchesWhenItsKeysPage() {
        AppHarness.launchSeededSimulatorTerminal(["VOICEMUX_UI_TEST_TOOLBAR_KEYS": Self.twoPagesOfToolbarKeys])
        guard let group = AXDriver.waitFor("terminal.toolbar-key-group", timeout: 5) else { return XCTFail("no group") }
        XCTAssertNotNil(AXDriver.waitFor("terminal.toolbar-keys", timeout: 5), "the keys don't page")
        guard let composer = AXDriver.find("terminal.composer.toggle") else { return XCTFail("no composer button") }
        // The row's gap (6 or 10 points), less what the composer button's touch area reaches into it.
        let gap = composer.accessibilityFrame.minX - group.accessibilityFrame.maxX
        XCTAssertGreaterThanOrEqual(gap, -0.5, "the keys run under the composer button")
        XCTAssertLessThanOrEqual(gap, 12, "the keys' glass stops \(gap) points short of the composer button")
    }

    func testAVideoAttachmentShowsAStillWithItsLength() {
        AppHarness.launchSeededSimulatorTerminal(["VOICEMUX_UI_TEST_COMPOSER_VIDEO": "1"])
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 5))
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        XCTAssertTrue(AXDriver.tap("terminal.composer.toggle"))

        guard let chip = AXDriver.waitFor("Preview Video", timeout: 10) else { return XCTFail("no video chip") }
        let hasLength = AppHarness.spin(timeout: 15) { chip.accessibilityValue == "0:13" }
        XCTAssertTrue(hasLength, "the chip reads \(String(describing: chip.accessibilityValue))")
        let frame = AXDriver.waitForSettled("Preview Video", timeout: 3)?.accessibilityFrame ?? chip.accessibilityFrame
        XCTAssertEqual(frame.width, frame.height, accuracy: 2, "A still fills a square chip, as a photo's does.")
        XCTAssertLessThan(frame.width, 100, "Not the wide file tile.")
        AppHarness.attachScreenshot("video-attachment-chip", to: self)
    }
}
