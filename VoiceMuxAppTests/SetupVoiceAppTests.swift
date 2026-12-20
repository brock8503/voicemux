import UIKit
import XCTest
@testable import VoiceMux

/// Setup's step 2, Voice: skipping it moves on and Done lists it skipped, and the Private agent switch starts folded
/// away (was two of SetupVoiceUITests). The agent is kept in memory (`VOICEMUX_UI_TEST_AGENT_STORE=memory`).
@MainActor
final class SetupVoiceAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testSkipVoiceMovesOnAndDoneListsItSkipped() {
        launchAtVoice()
        XCTAssertEqual(AXDriver.find("setup.secondary")?.accessibilityLabel, "Skip voice")
        press("setup.secondary")
        XCTAssertTrue(waitForHeader(containing: "Setup · 3 of 6"), "header: \(header())")
        for step in 0..<3 {
            XCTAssertNotNil(AXDriver.waitForSettled("setup.skip", timeout: 5), "no Skip on step \(step + 3)")
            press("setup.skip")
            AppHarness.spin(timeout: 0.5)
        }

        guard let voice = AXDriver.waitFor("setup.done.row.voice", timeout: 5) else {
            return XCTFail("Done has no voice row")
        }
        XCTAssertEqual(voice.accessibilityValue, "skipped")
    }

    /// The Private agent switch and its fields start folded away under a row of their own, and the row unfolds them.
    func testPrivateAgentStartsFoldedAway() {
        launchAtVoice()
        guard let fold = AXDriver.waitFor("setup.voice.private.more", timeout: 5) else {
            return XCTFail("no Private agent row")
        }
        XCTAssertEqual(fold.accessibilityValue, "Hidden")
        XCTAssertNil(AXDriver.find("setup.voice.private"), "the Private agent switch shows before unfolding")
        press("setup.voice.private.more")
        let shown = AppHarness.spin(timeout: 3) {
            AXDriver.find("setup.voice.private.more")?.accessibilityValue == "Shown"
        }
        XCTAssertTrue(shown, "the row didn't unfold")
        XCTAssertNotNil(AXDriver.waitFor("setup.voice.private", timeout: 3), "no Private agent switch")
        XCTAssertNil(AXDriver.find("setup.voice.tokenEndpoint"), "the endpoint shows with the switch off")
    }

    private func launchAtVoice() {
        AppHarness.launch(["VOICEMUX_UI_TEST_AGENT_STORE": "memory", "VOICEMUX_UI_TEST_SETUP_START": "voice"])
        XCTAssertNotNil(AXDriver.waitFor("setup.page.voice.checklist", timeout: 10), "no Voice page")
        XCTAssertTrue(waitForHeader(containing: "Setup · 2 of 6"), "header: \(header())")
    }

    /// Activates `key`'s element, or taps it where activation can't reach (a toolbar button).
    private func press(_ key: String) {
        if let element = AXDriver.waitFor(key, timeout: 5), element.accessibilityActivate() { return }
        XCTAssertTrue(TouchDriver.tap(key), "couldn't press \(key)")
    }

    private func header() -> String {
        AXDriver.find("setup.header")?.accessibilityLabel ?? ""
    }

    private func waitForHeader(containing text: String) -> Bool {
        AppHarness.spin(timeout: 5) { self.header().contains(text) }
    }
}
