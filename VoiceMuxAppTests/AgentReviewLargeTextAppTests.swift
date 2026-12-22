import UIKit
import XCTest
@testable import VoiceMux

/// "Tap to review" at the largest text size, upright: the drawer's transcript is shorter than the approval card, so
/// it opens at the card's foot, with Run and Don't Run above the composer. The AX XXXL sweep (2026-12-14) found
/// them under the composer, out of reach (was AgentReviewLargeTextUITests).
@MainActor
final class AgentReviewLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testReviewAtTheLargestTextSizeOpensAtTheCardsButtons() {
        UserDefaults.standard.set(false, forKey: AgentCheckInSettingsRow.isEnabledKey)
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_DOCKED_LAUNCH": "1",
            "VOICEMUX_UI_TEST_AGENT_SCRIPT": "review-approval-after-messages",
            "VOICEMUX_UI_TEST_AGENT_CONTROL": "recording"
        ], contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        Sched2.startDocked()
        XCTAssertNotNil(Sched2.button("agent.dock"))
        let review = AppHarness.spin(timeout: 5) {
            guard let line = AXDriver.find("agent.dock.line") else { return false }
            return line.accessibilityTraits.contains(.staticText)
                && line.accessibilityLabel?.contains("Tap to review") == true
        }
        XCTAssertTrue(review, "the bar never said Tap to review")
        // Tap when invited, as in XCUI. Waiting for all replies first can hide a pill covering Run.
        XCTAssertTrue(TouchDriver.tap("agent.dock"))

        let runIsHittable = {
            guard let button = AXDriver.find("agent.approval.t1.run") else { return false }
            return button.accessibilityTraits.contains(.button) && AXDriver.isHittable(button)
        }
        let shown = AppHarness.spin(timeout: 4, until: runIsHittable)
        // Run stays in reach once shown: nothing the drawer brings up after it, such as the transcript's "New
        // messages" pill for the replies below the card, may cover it.
        let coveredLater = shown && AppHarness.spin(timeout: 1.5) { !runIsHittable() }
        AppHarness.attachScreenshot("review-large-text", to: self)
        let run = AXDriver.find("agent.approval.t1.run")?.accessibilityFrame ?? .null
        XCTAssertTrue(shown, "Run isn't reachable: \(run)")
        let pill = AXDriver.find("agent.transcript.new-messages")?.accessibilityFrame
        XCTAssertFalse(coveredLater, "Run went out of reach after it showed: \(run), pill \(String(describing: pill))")
        XCTAssertTrue(AppHarness.spin(timeout: 5, until: Self.isDelivered), "the script's replies never all came")
        if AXDriver.find("agent.composer.field") != nil {
            XCTAssertTrue(AXDriver.textInput("agent.composer.field") is UITextView, "the composer isn't a text view")
            let composer = AXDriver.find("agent.composer.field")?.accessibilityFrame ?? .null
            XCTAssertLessThanOrEqual(run.maxY, composer.minY, "Run is under the composer")
        }
    }

    /// Whether the script's start has all reached the session: the call, then its twelve replies, the last one
    /// "part 12 of 12" and final.
    private static func isDelivered() -> Bool {
        guard let transcript = AppHarness.model?.agent.transcript,
              case .agent(_, let text, true)? = transcript.last else { return false }
        let replies = transcript.filter { if case .agent = $0 { true } else { false } }
        return replies.count == 12 && text.contains("part 12 of 12")
    }
}
