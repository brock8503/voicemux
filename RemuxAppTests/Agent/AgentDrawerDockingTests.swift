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
        try? await Task.sleep(for: docking.dismissalTimeout + .milliseconds(100))
        XCTAssertEqual(presented, 1, "the timeout presented a second time")
    }

    func testPresentsAfterTheTimeoutWhenTheDismissalNeverCompletes() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.drawerAppeared()
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        try? await Task.sleep(for: docking.dismissalTimeout + .milliseconds(200))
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

    /// A presentation queued after an earlier one ran gets the whole wait: the earlier one's timeout, gone
    /// with it, doesn't run it while the drawer is still up.
    func testAQueuedPresentationWaitsItsOwnTimeoutAfterAnEarlierOneRan() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(600))
        docking.session = session
        docking.drawerAppeared()
        var presented: [String] = []
        docking.presentAfterDocking { presented.append("A") }
        try? await Task.sleep(for: .milliseconds(300))
        docking.drawerDismissed()
        let ranA = await agentWaitUntil { presented == ["A"] }
        XCTAssertTrue(ranA)

        session.presentation = .expanded
        docking.drawerAppeared()
        docking.presentAfterDocking { presented.append("B") }
        // Past where A's timeout would have gone off, well short of B's own.
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(presented, ["A"], "B ran on A's timeout while the drawer was still up")

        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(presented, ["A", "B"], "B never ran on its own timeout")
    }

    func testPresentationsQueuedTogetherRunOnce() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(300))
        docking.session = session
        docking.drawerAppeared()
        var presented: [String] = []
        docking.presentAfterDocking { presented.append("A") }
        docking.presentAfterDocking { presented.append("B") }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(presented, ["A", "B"])
        docking.drawerDismissed()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(presented, ["A", "B"])
    }

    /// Expanded and available but with its sheet not up yet, the drawer counts as up: it docks, and the
    /// presentation waits.
    func testAnExpandedDrawerOnItsWayUpCountsAsPresented() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(300))
        docking.session = session
        docking.isAvailable = true
        XCTAssertTrue(docking.isDrawerUp)
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(presented, 0, "presented over a drawer on its way up")
        let didPresent = await agentWaitUntil { presented == 1 }
        XCTAssertTrue(didPresent)
    }

    func testAnUnavailableDrawerDoesNotHoldAPresentation() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.isAvailable = false
        var presented = 0
        docking.presentAfterDocking { presented += 1 }
        XCTAssertEqual(presented, 1)
    }

    // MARK: Held presentations

    private enum Held: Hashable { case alert, other }

    func testAHeldPresentationIsReleasedOnceTheDrawerHasGone() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.drawerAppeared()
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)

        holds.hold(.alert)
        XCTAssertEqual(session.presentation, .docked)
        XCTAssertFalse(holds.isClear(.alert))
        XCTAssertTrue(holds.isHeld(.alert))

        docking.drawerDismissed()
        let released = await agentWaitUntil { holds.isClear(.alert) }
        XCTAssertTrue(released)
        XCTAssertFalse(holds.isHeld(.alert))
    }

    func testAHoldTimesOutWhileTheSheetIsStillUpAndTheAlertStaysBlocked() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(100))
        docking.session = session
        docking.drawerAppeared()
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)

        holds.hold(.alert)
        let timedOut = await agentWaitUntil { !holds.isHeld(.alert) }
        XCTAssertTrue(timedOut, "the hold outlived the timeout")
        XCTAssertFalse(holds.isClear(.alert), "presented while the drawer's sheet is still up")

        docking.drawerDismissed()
        XCTAssertTrue(holds.isClear(.alert))
    }

    func testNothingIsHeldWhileTheDrawerIsDown() async {
        let session = await expandedSession()
        session.presentation = .docked
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.isAvailable = true
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)

        holds.hold(.alert)
        XCTAssertFalse(holds.isHeld(.alert))
        XCTAssertTrue(holds.isClear(.alert))
    }

    /// Whether the drawer is up is read when the hold is asked for, not when the holds were made.
    func testTheDrawerIsCheckedWhenTheHoldIsAskedFor() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)
        docking.drawerAppeared()

        holds.hold(.alert)
        XCTAssertTrue(holds.isHeld(.alert))
    }

    func testAPresentationWithdrawnWhileQueuedIsReleasedAndOthersStayHeld() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .seconds(5))
        docking.session = session
        docking.drawerAppeared()
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)

        holds.hold(.alert)
        holds.hold(.other)
        holds.withdraw(.alert)
        XCTAssertFalse(holds.isHeld(.alert))
        XCTAssertTrue(holds.isHeld(.other))

        docking.drawerDismissed()
        let released = await agentWaitUntil { holds.isClear(.other) }
        XCTAssertTrue(released)
        XCTAssertTrue(holds.isClear(.alert))
    }

    func testHoldingTwiceQueuesOnce() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .seconds(5))
        docking.session = session
        docking.drawerAppeared()
        let holds = AgentDrawerHeldPresentations<Held>(docking: docking)

        holds.hold(.alert)
        holds.hold(.alert)
        XCTAssertEqual(docking.queuedCount, 1)
    }
}
