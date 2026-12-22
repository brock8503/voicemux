import UIKit
import XCTest
@testable import VoiceMux

/// With no key saved, Settings' Agent Prompt row says “Needs a key” on one line under its title, even at AX XXXL.
/// The original regression wrapped “a key” back to the leading edge of the row.
@MainActor
final class ElevenLabsPromptRowLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testThePromptRowSaysWhatItNeedsWholeUnderItsTitleAtTheLargestTextSize() throws {
        // Match AgentAppLaunch's Home launch, but set the Dynamic Type size before building the view.
        UserDefaults.standard.set(false, forKey: AgentCheckInSettingsRow.isEnabledKey)
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_DOCKED_LAUNCH"] = "1"
        environment["VOICEMUX_UI_TEST_AGENT_SCRIPT"] = "live-on-start"
        AppHarness.launch(environment, contentSize: .accessibilityExtraExtraExtraLarge)
        Sched2.openSettingsFromHome()
        let key = "elevenlabs.settings.prompt"
        let found = try XCTUnwrap(AXDriver.scroll("settings.form", untilFinds: key, maxPages: 60))
        AXDriver.scrollToVisible(found)
        let row = try XCTUnwrap(AXDriver.waitForSettled(key, timeout: 2))
        XCTAssertTrue(Sched2.isButton(row), "Agent Prompt isn't a button")
        let window = try XCTUnwrap(AppHarness.root).accessibilityFrame
        let frame = row.accessibilityFrame
        XCTAssertGreaterThanOrEqual(frame.minY, window.minY)
        XCTAssertLessThanOrEqual(frame.maxY, window.maxY - 34)
        XCTAssertTrue(AXDriver.isHittable(row), "Agent Prompt can't be tapped")
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("prompt-row", to: self)

        let texts = AXDriver.findAllByLabel { $0 == "Agent Prompt" || $0 == "Needs a key" }.filter {
            $0 !== row && $0.accessibilityTraits.contains(.staticText)
                && row.accessibilityFrame.insetBy(dx: -1, dy: -1).contains($0.accessibilityFrame)
        }
        let title = try XCTUnwrap(texts.first { $0.accessibilityLabel == "Agent Prompt" }).accessibilityFrame
        let needs = try XCTUnwrap(texts.first { $0.accessibilityLabel == "Needs a key" }).accessibilityFrame
        // Eleven monospaced characters span about five line heights, but only two if broken across two lines.
        XCTAssertGreaterThan(needs.width, needs.height * 3.5, "Needs a key broke: \(needs)")
        XCTAssertGreaterThanOrEqual(needs.minY, title.maxY - 1, "Needs a key isn't under the title")
        XCTAssertEqual(needs.minX, title.minX, accuracy: 1, "Needs a key isn't lined up with the title")
    }
}
