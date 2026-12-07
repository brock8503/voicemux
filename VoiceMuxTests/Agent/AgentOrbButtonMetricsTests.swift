import XCTest
@testable import VoiceMux

/// Every orb button is one size: the drawer's was smaller than the toolbar's beside the keys.
@MainActor
final class AgentOrbButtonMetricsTests: XCTestCase {
    func testEveryOrbButtonDrawsTheSameOrb() {
        let diameter = AgentOrbButtonMetrics.diameter
        XCTAssertEqual(AgentIdleToolbar.orbDiameter, diameter, "the toolbar's")
        XCTAssertEqual(AgentDrawerView.voiceOrbDiameter, diameter, "the drawer's")
        XCTAssertEqual(AgentDockView.orbDiameter, diameter, "the agent's bar's")
        XCTAssertEqual(AgentAskBar.orbDiameter, diameter, "Home's bar's")
    }

    /// The tap target is the toolbar orb's: its key and the group's touch padding, 44 across and the row's height.
    func testTheTapTargetIsTheToolbarOrbs() {
        XCTAssertEqual(AgentOrbButtonMetrics.target.width, 44)
        XCTAssertEqual(AgentOrbButtonMetrics.target.height, GhosttyKeyboardChromeSizing.baselineHeight)
    }
}
