import XCTest
@testable import VoiceMux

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
    /// with it, doesn't run it while the drawer is still up. B is queued a second after A, so A's timeout and
    /// B's are a second apart, and each check is half a second from both.
    func testAQueuedPresentationWaitsItsOwnTimeoutAfterAnEarlierOneRan() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(2000))
        docking.session = session
        docking.drawerAppeared()
        var presented: [String] = []
        docking.presentAfterDocking { presented.append("A") }
        try? await Task.sleep(for: .milliseconds(1000))
        docking.drawerDismissed()
        let ranA = await agentWaitUntil { presented == ["A"] }
        XCTAssertTrue(ranA)

        session.presentation = .expanded
        docking.drawerAppeared()
        docking.presentAfterDocking { presented.append("B") }
        // Past where A's timeout would have gone off, well short of B's own.
        try? await Task.sleep(for: .milliseconds(1500))
        XCTAssertEqual(presented, ["A"], "B ran on A's timeout while the drawer was still up")

        let ranB = await agentWaitUntil { presented == ["A", "B"] }
        XCTAssertTrue(ranB, "B never ran on its own timeout")
    }

    func testPresentationsQueuedTogetherRunOnce() async {
        let session = await expandedSession()
        let docking = AgentDrawerDocking(dismissalTimeout: .milliseconds(300))
        docking.session = session
        docking.drawerAppeared()
        var presented: [String] = []
        docking.presentAfterDocking { presented.append("A") }
        docking.presentAfterDocking { presented.append("B") }
        let ran = await agentWaitUntil { presented == ["A", "B"] }
        XCTAssertTrue(ran, "presented: \(presented)")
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

    // MARK: The voice screen

    private func voiceSession() async -> AgentSession {
        let (session, _) = makeSession(script: .liveOnStart)
        await session.launch(mode: .voice, presentation: .voice)
        return session
    }

    /// A presentation of the terminal's or the shell's can't come up over the voice screen's cover either: the
    /// voice screen goes back to the dock first.
    func testDocksTheVoiceScreenThenPresentsAfterItHasGone() async {
        let session = await voiceSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.isVoiceAvailable = true
        docking.voiceAppeared()
        var presented = 0

        docking.presentAfterDocking { presented += 1 }

        XCTAssertEqual(session.presentation, .docked)
        XCTAssertEqual(presented, 0, "presented while the voice screen was still up")
        docking.voiceDismissed()
        let didPresent = await agentWaitUntil { presented == 1 }
        XCTAssertTrue(didPresent)
    }

    func testAVoiceScreenOnItsWayUpCountsAsUp() async {
        let session = await voiceSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.isVoiceAvailable = true
        XCTAssertTrue(docking.isDrawerUp)
        docking.isVoiceAvailable = false
        XCTAssertFalse(docking.isDrawerUp, "a voice screen that can't show holds nothing")
    }

    func testDockLeavesTheVoiceScreenAlone() async {
        let session = await voiceSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.voiceAppeared()

        // The terminal taking the keyboard docks the drawer; it must not end voice mode.
        docking.dock()

        XCTAssertEqual(session.presentation, .voice)
    }

    func testAHeldAlertWaitsForTheVoiceScreen() async {
        let session = await voiceSession()
        let docking = AgentDrawerDocking()
        docking.session = session
        docking.isVoiceAvailable = true
        docking.voiceAppeared()
        let holds = AgentDrawerHeldPresentations<String>(docking: docking)

        holds.hold("alert")
        XCTAssertFalse(holds.isClear("alert"))

        docking.voiceDismissed()
        let cleared = await agentWaitUntil { holds.isClear("alert") }
        XCTAssertTrue(cleared)
    }
}
