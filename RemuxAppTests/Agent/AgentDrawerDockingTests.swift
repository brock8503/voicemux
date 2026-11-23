import XCTest
@testable import Remux

@MainActor final class AgentDrawerDockingTests: XCTestCase {
    private func expandedSession() async -> AgentSession {
        let (session, _) = makeSession(script: .liveOnStart)
        await session.launch(mode: .text)
        session.presentation = .expanded
        return session
    }

    func testPresentsAtOnceWithoutTheDrawer() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        XCTAssertEqual(presented, 1)
        XCTAssertEqual(session.presentation, .expanded, "nothing to dock while the drawer isn't up")
    }

    func testDocksThenPresentsAfterTheDrawerHasGone() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.drawerAppeared()
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(presented, 0, "presented while the drawer's sheet was still up")

        docking.drawerDismissed()
        let didPresent = await agentWaitUntil { presented == 1 }
        XCTAssertTrue(didPresent)
        XCTAssertEqual(session.presentation, .docked, "the drawer came back")
        try? await Task.sleep(for: AgentDrawerDocking.dismissalTimeout + .milliseconds(100))
        XCTAssertEqual(presented, 1, "the timeout presented a second time")
    }

    func testPresentsAfterTheTimeoutWhenTheDismissalNeverCompletes() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.drawerAppeared()
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        try? await Task.sleep(for: AgentDrawerDocking.dismissalTimeout + .milliseconds(200))
        XCTAssertEqual(presented, 1)
    }

    func testDockOnlyActsWhenExpanded() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        session.presentation = .hidden
        docking.dock()
        XCTAssertEqual(session.presentation, .hidden)
        session.presentation = .expanded
        docking.dock()
        XCTAssertEqual(session.presentation, .docked)
    }
}
