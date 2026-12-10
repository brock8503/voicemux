import XCTest
@testable import VoiceMux

/// The accent circle buttons are one family, one size: every orb button, a composer's send button and the
/// menu's swipe Edit button, at 30 points on compact screens and 34 otherwise.
@MainActor
final class AgentOrbButtonMetricsTests: XCTestCase {
    func testEveryAccentCircleIsOneSize() {
        XCTAssertEqual(AccentCircleMetrics.diameter(isCompact: true), 30)
        XCTAssertEqual(AccentCircleMetrics.diameter(isCompact: false), 34)
        for isCompact in [true, false] {
            let diameter = AccentCircleMetrics.diameter(isCompact: isCompact)
            let size = isCompact ? "compact" : "regular"
            XCTAssertEqual(AgentOrbButtonMetrics.diameter(isCompact: isCompact), diameter, "the orb's, \(size)")
            XCTAssertEqual(AgentIdleToolbar.orbDiameter(isCompact: isCompact), diameter, "the toolbar's, \(size)")
            XCTAssertEqual(AgentDrawerView.voiceOrbDiameter(isCompact: isCompact), diameter, "the drawer's, \(size)")
            XCTAssertEqual(AgentDockView.orbDiameter(isCompact: isCompact), diameter, "the agent's bar's, \(size)")
            XCTAssertEqual(AgentAskBar.orbDiameter(isCompact: isCompact), diameter, "Home's bar's, \(size)")
            XCTAssertEqual(GhosttyComposeBar.sendDiameter(isCompact: isCompact), diameter, "the send button's, \(size)")
            XCTAssertEqual(
                TerminalNavigationSwipe.editCircleDiameter(isCompact: isCompact), diameter, "the swipe Edit's, \(size)"
            )
        }
    }

    /// The tap target is the toolbar orb's: its key and the group's touch padding, 44 across and the row's height.
    func testTheTapTargetIsTheToolbarOrbs() {
        XCTAssertEqual(AgentOrbButtonMetrics.target.width, 44)
        XCTAssertEqual(AgentOrbButtonMetrics.target.height, GhosttyKeyboardChromeSizing.baselineHeight)
    }
}
