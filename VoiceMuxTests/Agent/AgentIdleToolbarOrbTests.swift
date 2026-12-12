@testable import VoiceMux
import XCTest

/// The small toolbar's orb stands still for the agent, except where the dock folds into it during a conversation:
/// there it is the bar's orb, folded, and follows the session's meter as the bar's did.
final class AgentIdleToolbarOrbTests: XCTestCase {
    func testTheFoldedDocksOrbFollowsTheMeterDuringAConversation() {
        XCTAssertTrue(AgentIdleToolbar.orbFollowsMeter(phase: .live, isFolded: true))
        XCTAssertTrue(AgentIdleToolbar.orbFollowsMeter(phase: .connecting, isFolded: true))
    }

    /// Once the conversation is over, the folded orb only stands for the agent again.
    func testTheFoldedDocksOrbIsStillOnceTheConversationEnds() {
        XCTAssertFalse(AgentIdleToolbar.orbFollowsMeter(phase: .ended(reason: nil), isFolded: true))
        XCTAssertFalse(AgentIdleToolbar.orbFollowsMeter(phase: .failed(message: "lost"), isFolded: true))
    }

    /// Home's and the terminal bar's idle toolbars keep a still orb.
    func testTheIdleToolbarsOrbIsStill() {
        for phase in [AgentPhase.idle, .connecting, .live, .ended(reason: nil)] {
            XCTAssertFalse(AgentIdleToolbar.orbFollowsMeter(phase: phase, isFolded: false), "\(phase)")
        }
    }
}
