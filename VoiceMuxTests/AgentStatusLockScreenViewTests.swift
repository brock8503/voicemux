import SwiftUI
import XCTest

@testable import VoiceMux

/// The lock screen banner: what VoiceOver reads for it, and how it dims in place when its counts go stale.
@MainActor
final class AgentStatusLockScreenViewTests: XCTestCase {
    func testVoiceOverReadsBothCounts() {
        XCTAssertEqual(
            AgentStatusViews.accessibilityLabel(AgentStatusCounts(working: 3, waiting: 1)),
            "3 agents working, 1 waiting"
        )
        XCTAssertEqual(
            AgentStatusViews.accessibilityLabel(AgentStatusCounts(working: 1, waiting: 0)),
            "1 agent working, 0 waiting"
        )
    }

    /// The minimal island shows the waiting count when anything waits, else the working one.
    func testTheMinimalIslandPrefersWaiting() {
        let waiting = AgentStatusViews.minimal(AgentStatusCounts(working: 2, waiting: 1))
        XCTAssertEqual(waiting.state, .needsAttention)
        XCTAssertEqual(waiting.count, 1)
        let working = AgentStatusViews.minimal(AgentStatusCounts(working: 2, waiting: 0))
        XCTAssertEqual(working.state, .working)
        XCTAssertEqual(working.count, 2)
    }

    /// Stale counts dim where they stand: the banner keeps its size, and only its look changes.
    func testDimmedBannerKeepsItsLayout() throws {
        let current = try render(isCurrent: true)
        let dimmed = try render(isCurrent: false)
        XCTAssertEqual(current.width, dimmed.width)
        XCTAssertEqual(current.height, dimmed.height)
        XCTAssertNotEqual(current.dataProvider?.data as Data?, dimmed.dataProvider?.data as Data?, "nothing dimmed")
    }

    private func render(isCurrent: Bool) throws -> CGImage {
        let state = AgentStatusAttributes.ContentState(
            counts: AgentStatusCounts(working: 3, waiting: 1),
            isCurrent: isCurrent
        )
        let renderer = ImageRenderer(
            content: AgentStatusLockScreenView(state: state, orb: AgentOrb.colors(theme: .dracula))
                .frame(width: 360)
        )
        renderer.scale = 2
        return try XCTUnwrap(renderer.cgImage, "nothing rendered")
    }
}
