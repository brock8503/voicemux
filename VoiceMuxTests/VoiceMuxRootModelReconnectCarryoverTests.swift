import Combine
import UIKit
import XCTest
@testable import VoiceMux

/// The root's part in a reconnect: when it keeps the last screen, when it drops it, and where the input typed
/// while offline goes.
@MainActor
final class VoiceMuxRootModelReconnectCarryoverTests: XCTestCase {
    // MARK: Freeze and thaw decisions

    func testLastScreenDecision() {
        typealias Model = VoiceMuxRootModel
        let lost = TerminalDisconnectReason(kind: .transportIO, message: "closed")
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .connected, source: .manualButton, hasFrozenFrame: false), .freeze)
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .connected, source: .foreground, hasFrozenFrame: false), .freeze)
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .disconnected(lost), source: .transportLoss, hasFrozenFrame: false), .freeze)
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .disconnected(lost), source: .keepaliveTimeout, hasFrozenFrame: false), .freeze)
        // A manual reconnect from the error panel has no screen worth keeping.
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .disconnected(lost), source: .manualButton, hasFrozenFrame: false), .keep)
        // A session that never drew.
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .connecting, source: .transportLoss, hasFrozenFrame: false), .keep)
        // A reconnect that follows another keeps the screen the first one took.
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .reconnecting(.transportLoss), source: .transportLoss, hasFrozenFrame: true), .keep)
        XCTAssertEqual(Model.lastScreenDecision(runtimeState: .connected, source: .manualButton, hasFrozenFrame: true), .keep)
        for state: TerminalRuntimeState in [.connected, .connecting, .disconnected(lost)] {
            XCTAssertEqual(Model.lastScreenDecision(runtimeState: state, source: .restart, hasFrozenFrame: true), .discard)
        }
    }

    func testRestartDropsTheLastScreenAndHeldInput() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        carryover.holdText("abc")

        harness.model.reconnectActiveSession(a.id, source: .restart)

        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertTrue(carryover.heldInput.isEmpty)
    }

    // MARK: The wide terminal's pan

    /// A reconnect gives the session a new instance, which builds its screen again; the new screen's entry has
    /// the session's pan, so a wide window stays where the user panned it.
    func testAReconnectKeepsThePan() async throws {
        let (harness, a, _) = try await connectedPair()
        let before = try XCTUnwrap(harness.model.activeTerminalScreenEntries.first { $0.id == a.id })
        before.reconnectCarryover.horizontalPan.setRange(maxOffset: 400)
        before.reconnectCarryover.horizontalPan.pan(by: -150)

        harness.model.reconnectActiveSession(a.id, source: .transportLoss)

        let after = try XCTUnwrap(harness.model.activeTerminalScreenEntries.first { $0.id == a.id })
        XCTAssertNotEqual(after.instanceID, before.instanceID, "the reconnect didn't build a new screen")
        XCTAssertTrue(after.reconnectCarryover.horizontalPan === before.reconnectCarryover.horizontalPan)
        XCTAssertEqual(after.reconnectCarryover.horizontalPan.offset, 150)
    }

    /// Another session's window starts at its left edge, and so does a restart's new, empty session.
    func testAnotherSessionAndARestartStartAtTheLeftEdge() async throws {
        let (harness, a, b) = try await connectedPair()
        let pan = harness.model.reconnectCarryover(for: a.id).horizontalPan
        pan.setRange(maxOffset: 400)
        pan.pan(by: -150)

        XCTAssertFalse(harness.model.reconnectCarryover(for: b.id).horizontalPan === pan)
        XCTAssertEqual(harness.model.reconnectCarryover(for: b.id).horizontalPan.offset, 0)

        harness.model.reconnectActiveSession(a.id, source: .restart)

        XCTAssertEqual(harness.model.reconnectCarryover(for: a.id).horizontalPan.offset, 0)
    }

    /// A closed session's pan goes with it: opened again, its window starts at the left edge.
    func testClosingTheSessionDropsThePan() async throws {
        let (harness, a, _) = try await connectedPair()
        let pan = harness.model.reconnectCarryover(for: a.id).horizontalPan
        pan.setRange(maxOffset: 400)
        pan.pan(by: -150)

        harness.model.disconnectActiveSession(a.id)

        XCTAssertFalse(harness.model.reconnectCarryover(for: a.id).horizontalPan === pan)
        XCTAssertEqual(harness.model.reconnectCarryover(for: a.id).horizontalPan.offset, 0)
    }

    // MARK: Offer on connected

    func testHeldInputIsOfferedWhenTheSelectedSessionConnects() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        carryover.holdText("abc")
        XCTAssertEqual(harness.model.state, .terminal(a.id))

        connect(a.id, in: harness)

        // Connected but not drawn: the last screen stays and what was typed is still held.
        XCTAssertEqual(harness.model.composer.draft, "")
        XCTAssertEqual(carryover.heldInput.text, "abc")
        XCTAssertTrue(carryover.hasFrozenFrame)

        harness.model.handleReconnectedScreenDrawn(a.id)

        XCTAssertEqual(harness.model.composer.draft, "abc")
        XCTAssertTrue(harness.model.composer.isHeldInput)
        XCTAssertTrue(carryover.heldInput.isEmpty)
        XCTAssertFalse(carryover.hasFrozenFrame)
    }

    /// A screen that draws before its session reports connected drops the last screen, and the held input
    /// waits for the connection.
    func testHeldInputWaitsForTheConnectionWhenTheScreenDrawsFirst() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        carryover.holdText("abc")

        harness.model.handleReconnectedScreenDrawn(a.id)

        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertEqual(harness.model.composer.draft, "")
        XCTAssertEqual(carryover.heldInput.text, "abc")

        connect(a.id, in: harness)

        XCTAssertEqual(harness.model.composer.draft, "abc")
        XCTAssertTrue(carryover.heldInput.isEmpty)
    }

    /// The composer is shared, so A's text must not open in B's composer, where Send would deliver it to B.
    func testHeldInputWaitsWhileAnotherSessionIsShown() async throws {
        let (harness, a, b) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.holdText("abc")
        harness.model.showActiveSession(b.id)
        XCTAssertEqual(harness.model.state, .terminal(b.id))

        connect(a.id, in: harness)

        XCTAssertEqual(harness.model.composer.draft, "")
        XCTAssertFalse(harness.model.composer.isHeldInput)
        XCTAssertEqual(carryover.heldInput.text, "abc")

        harness.model.showActiveSession(a.id)

        XCTAssertEqual(harness.model.state, .terminal(a.id))
        XCTAssertEqual(harness.model.composer.draft, "abc")
        XCTAssertTrue(harness.model.composer.isHeldInput)
        XCTAssertTrue(carryover.heldInput.isEmpty)
    }

    // MARK: Failed reconnect

    func testAFailedReconnectDropsTheLastScreenButKeepsHeldInput() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .manualButton)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        carryover.holdText("abc")
        let instanceID = try XCTUnwrap(session(a.id, in: harness)?.instanceID)

        let reason = TerminalDisconnectReason(kind: .authentication, message: "denied")
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: a.id, instanceID: instanceID, state: .disconnected(reason), source: .runtime
        ))

        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertEqual(carryover.heldInput.text, "abc")
        XCTAssertEqual(harness.model.composer.draft, "")
    }

    /// On a phone the connection dies while the app is suspended and the automatic retry fails there too, with
    /// no network. Coming back to the foreground retries once more, and that retry must still show the last
    /// screen under the pill instead of the full-screen opening state.
    func testARetryThatFailsInTheBackgroundKeepsTheLastScreenForTheForegroundRetry() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        XCTAssertEqual(harness.model.state, .terminal(a.id))
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        harness.model.handleAppLifecyclePhase(.background)
        let lost = TerminalDisconnectReason(kind: .transportIO, message: "closed")

        func report(_ source: TerminalRuntimeStateUpdateSource) throws -> ActiveSessionRuntimeTransitionOutcome {
            let instanceID = try XCTUnwrap(session(a.id, in: harness)?.instanceID)
            return harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
                workspaceID: a.id, instanceID: instanceID, state: .disconnected(lost), source: source
            ))
        }
        // The connection drops, and its automatic retry starts.
        guard case .automaticReconnectStarted = try report(.runtime) else { return XCTFail("no retry") }
        // That retry fails in the background; its source has had its one attempt.
        guard case .automaticReconnectSkipped = try report(.runtime) else { return XCTFail("retried twice") }
        XCTAssertTrue(carryover.hasFrozenFrame, "a retry still to come keeps the last screen")

        // The failed runtime's foreground report. (Driving the root to `.active` here would instead have the
        // harness runtime, which has no tmux session, report that it failed to start.)
        guard case .automaticReconnectStarted(.foreground, _) = try report(.foreground) else {
            return XCTFail("no foreground retry")
        }

        XCTAssertTrue(carryover.hasFrozenFrame)
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                .starting,
                sessionRuntimeState: session(a.id, in: harness)?.runtimeState,
                hasPriorFrame: carryover.hasFrozenFrame
            ),
            .reconnecting
        )
    }

    // MARK: Long background

    /// After a long suspension the retry made in the background can still be connecting when the app comes
    /// back, so the runtime has no failure to report then and no foreground retry is made. When that retry
    /// fails in the foreground its source has had its attempt, and the foreground retry it is still owed is
    /// made instead, under the last screen.
    func testARetryStillConnectingAtForegroundGetsTheForegroundRetryWhenItFails() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        harness.model.handleAppLifecyclePhase(.background)
        guard case .automaticReconnectStarted(.transportLoss, _) = try report(.disconnected(Self.lost), .runtime, a.id, harness) else {
            return XCTFail("no retry")
        }
        harness.model.handleAppLifecyclePhase(.active)
        // The harness runtime, which has no tmux session, reports that it failed to start when it is brought
        // to the foreground; a device's retry is still connecting then. Put back the screen that drops.
        carryover.keep(UIView())
        // The harness runtime fails again as the new retry starts, so look at the screen as the retry begins.
        var keptAsTheRetryBegan: Bool?
        let observation = harness.model.$activeSessions.sink { sessions in
            guard keptAsTheRetryBegan == nil,
                  sessions.first(where: { $0.id == a.id })?.runtimeState == .reconnecting(.foreground) else { return }
            keptAsTheRetryBegan = carryover.hasFrozenFrame
        }
        defer { observation.cancel() }

        let outcome = try report(.disconnected(Self.lost), .runtime, a.id, harness)

        guard case .automaticReconnectStarted(.foreground, _) = outcome else {
            return XCTFail("expected the owed foreground retry, got \(outcome)")
        }
        XCTAssertEqual(keptAsTheRetryBegan, true)
    }

    /// With no network while suspended, the background retry finds the server unreachable. That is not a
    /// settled failure: the foreground retry still comes, and shows the last screen.
    func testABackgroundRetryThatFindsTheServerUnreachableKeepsTheScreenForTheForegroundRetry() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        harness.model.handleAppLifecyclePhase(.background)
        _ = try report(.disconnected(Self.lost), .runtime, a.id, harness)

        _ = try report(.disconnected(Self.unreachable), .runtime, a.id, harness)
        XCTAssertTrue(carryover.hasFrozenFrame, "the foreground retry is still to come")

        let outcome = try report(.disconnected(Self.unreachable), .foreground, a.id, harness)
        guard case .automaticReconnectStarted(.foreground, _) = outcome else {
            return XCTFail("expected a foreground retry, got \(outcome)")
        }
        XCTAssertTrue(carryover.hasFrozenFrame)
        XCTAssertEqual(reconnectingOverlay(a.id, harness), .reconnecting)
    }

    /// The foreground retry is one per return to the foreground, not one per connection: a session whose
    /// foreground retry failed gets another the next time the app comes back.
    func testEachReturnFromTheBackgroundGetsAForegroundRetry() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        harness.model.handleAppLifecyclePhase(.background)
        guard case .automaticReconnectStarted(.foreground, _) = try report(.disconnected(Self.lost), .foreground, a.id, harness) else {
            return XCTFail("no foreground retry")
        }
        guard case .automaticReconnectSkipped = try report(.disconnected(Self.lost), .foreground, a.id, harness) else {
            return XCTFail("two foreground retries for one return")
        }

        harness.model.handleAppLifecyclePhase(.background)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())

        let outcome = try report(.disconnected(Self.lost), .foreground, a.id, harness)
        guard case .automaticReconnectStarted(.foreground, _) = outcome else {
            return XCTFail("expected a foreground retry, got \(outcome)")
        }
        XCTAssertTrue(carryover.hasFrozenFrame)
    }

    /// Returning to the foreground races the pool's connection check against the runtime's own check. When the
    /// pool's wins and the reconnect starts, the replaced runtime's late foreground report is stale and leaves
    /// the last screen alone.
    func testTheReplacedRuntimesLateForegroundReportKeepsTheScreen() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        harness.model.handleAppLifecyclePhase(.background)
        let replaced = try XCTUnwrap(session(a.id, in: harness)?.instanceID)
        _ = try report(.disconnected(Self.lost), .runtime, a.id, harness)

        let outcome = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: a.id, instanceID: replaced, state: .disconnected(Self.lost), source: .foreground
        ))

        guard case .staleInstance = outcome else { return XCTFail("expected stale, got \(outcome)") }
        XCTAssertTrue(carryover.hasFrozenFrame)
    }

    /// Once the foreground retry has failed too, nothing more is coming: the failure panel shows, without the
    /// last screen.
    func testAForegroundRetryThatFailsSettlesOnTheFailurePanel() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        harness.model.handleAppLifecyclePhase(.background)
        _ = try report(.disconnected(Self.lost), .runtime, a.id, harness)
        harness.model.handleAppLifecyclePhase(.active)
        carryover.keep(UIView())
        _ = try report(.disconnected(Self.lost), .runtime, a.id, harness)

        let outcome = try report(.disconnected(Self.lost), .runtime, a.id, harness)

        guard case .automaticReconnectSkipped = outcome else { return XCTFail("expected settled, got \(outcome)") }
        XCTAssertFalse(carryover.hasFrozenFrame)
    }

    /// The on-device sequence: the connection drops in the background and its retry starts; the app comes back
    /// while that retry is still connecting, and the retry's runtime, not attached yet, answers the return with a
    /// disconnected report. The retry is still in flight, so the last screen stays until the new screen draws.
    func testAForegroundDisconnectReportDuringAnInFlightRetryKeepsTheScreen() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        harness.model.handleAppLifecyclePhase(.background)
        guard case .automaticReconnectStarted(.transportLoss, _) = try report(.disconnected(Self.lost), .runtime, a.id, harness)
        else { return XCTFail("no transport-loss retry") }
        harness.model.handleAppLifecyclePhase(.active)

        let outcome = try report(.disconnected(Self.unknown), .foreground, a.id, harness)

        if case .applied(.disconnected) = outcome { XCTFail("the in-flight retry was overridden: \(outcome)") }
        XCTAssertTrue(carryover.hasFrozenFrame, "a retry in flight keeps the last screen")
        XCTAssertEqual(session(a.id, in: harness)?.runtimeState, .reconnecting(.transportLoss))
        XCTAssertEqual(reconnectingOverlay(a.id, harness), .reconnecting)

        _ = try report(.connecting, .runtime, a.id, harness)
        XCTAssertTrue(carryover.hasFrozenFrame, "the last screen stays until the new screen draws")
        XCTAssertEqual(reconnectingOverlay(a.id, harness), .reconnecting)
    }

    /// With no retry in flight, a foreground disconnected report that starts no retry is a settled failure, as
    /// before: the failure panel shows without the last screen.
    func testAForegroundDisconnectReportWithNoRetryInFlightSettles() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.showActiveSession(a.id)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())

        let outcome = try report(.disconnected(Self.unknown), .foreground, a.id, harness)

        XCTAssertEqual(outcome, .applied(.disconnected(Self.unknown)))
        XCTAssertFalse(carryover.hasFrozenFrame)
    }

    // MARK: Disconnect

    func testDisconnectRemovesTheCarryover() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.holdText("abc")

        harness.model.disconnectActiveSession(a.id)

        XCTAssertFalse(harness.model.reconnectCarryover(for: a.id) === carryover)
        XCTAssertTrue(harness.model.reconnectCarryover(for: a.id).heldInput.isEmpty)
    }

    // MARK: Routing into the hold

    /// What the terminal screen does with keys while it reconnects (`sendTerminalText`, `sendTerminalPaste`
    /// and `sendTerminalKeyEvent` hand them to these): it holds them, and nothing reaches a transport.
    func testKeysWhileReconnectingGoToTheHoldAndNotTheTransport() async throws {
        let transport = WriteCounter()
        let (harness, a, _) = try await connectedPair(transportFactory: { _, _, _ in RecordingTransport(counter: transport) })
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        carryover.keep(UIView())
        let writesBefore = transport.writeCount

        carryover.holdText("gitt")
        carryover.holdKeyEvent(GhosttySurfaceKeyEvent(keyCode: .backspace))
        carryover.holdKeyEvent(GhosttySurfaceKeyEvent(action: .release, keyCode: .backspace))
        carryover.holdText(" push")
        carryover.holdKeyEvent(GhosttySurfaceKeyEvent(keyCode: .enter))
        carryover.holdKeyEvent(GhosttySurfaceKeyEvent(keyCode: .arrowUp))

        XCTAssertEqual(carryover.heldInput.text, "git push")
        XCTAssertEqual(transport.writeCount, writesBefore)
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                .starting,
                sessionRuntimeState: session(a.id, in: harness)?.runtimeState,
                hasPriorFrame: carryover.hasFrozenFrame
            ),
            .reconnecting,
            "the screen holds input exactly while it shows reconnecting"
        )
    }

    // MARK: Kept live terminal

    func testKeepingALiveTerminalCountsAsALastScreenAndThawReleasesIt() {
        let carryover = GhosttyReconnectCarryover()
        var releases = 0
        let kept = keptTerminal { releases += 1 }

        carryover.keep(live: kept)

        XCTAssertTrue(carryover.hasFrozenFrame)
        XCTAssertTrue(carryover.liveTerminal === kept)
        carryover.thaw()
        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertNil(carryover.liveTerminal)
        XCTAssertEqual(releases, 1)
        carryover.thaw()
        kept.release()
        XCTAssertEqual(releases, 1, "a kept terminal is released once")
    }

    /// A last screen held for the fit fades out as it gives way, so its kept terminal is released only after the
    /// fade; the next reconnect's last screen gives way at once again.
    func testAScreenHeldForTheFitIsReleasedAfterItsFade() {
        let carryover = GhosttyReconnectCarryover()
        var releases = 0
        carryover.keep(live: keptTerminal { releases += 1 })
        carryover.fadeOutOnThaw()

        carryover.thaw()

        XCTAssertFalse(carryover.hasFrozenFrame, "the screen gives way at once, fading")
        XCTAssertEqual(releases, 0, "released before its fade ended")
        let faded = expectation(description: "released after the fade")
        DispatchQueue.main.asyncAfter(deadline: .now() + GhosttyReconnectCarryover.fadeDuration + 0.2) {
            faded.fulfill()
        }
        wait(for: [faded], timeout: 2)
        XCTAssertEqual(releases, 1)

        carryover.keep(live: keptTerminal { releases += 1 })
        XCTAssertFalse(carryover.fadesOut, "the next reconnect's screen kept the fade")
        carryover.thaw()
        XCTAssertEqual(releases, 2)
    }

    /// A reconnect that follows another ends the first one's wait for its window to fit, and its veil, so the
    /// first wait's limit can't drop the screen the second one kept.
    func testAReconnectEndsAnEarlierWaitForTheWindowToFit() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        let wait = carryover.fitWait
        carryover.isAwaitingFit = true
        carryover.isFitVeiled = true

        harness.model.reconnectActiveSession(a.id, source: .transportLoss)

        XCTAssertFalse(carryover.isAwaitingFit)
        XCTAssertFalse(carryover.isFitVeiled)
        XCTAssertGreaterThan(carryover.fitWait, wait, "the earlier wait could still end")
    }

    func testKeepingAnotherLiveTerminalReleasesTheFirst() {
        let carryover = GhosttyReconnectCarryover()
        var released: [String] = []
        carryover.keep(UIView())
        carryover.keep(live: keptTerminal { released.append("first") })
        XCTAssertNil(carryover.frozenFrame, "the live terminal replaces the picture")
        carryover.keep(live: keptTerminal { released.append("second") })
        XCTAssertEqual(released, ["first"])
        carryover.thaw()
        XCTAssertEqual(released, ["first", "second"])
    }

    func testAReconnectFollowingAnotherKeepsTheFirstLiveTerminal() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var releases = 0
        let kept = keptTerminal { releases += 1 }
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        carryover.keep(live: kept)

        harness.model.reconnectActiveSession(a.id, source: .transportLoss)

        XCTAssertTrue(carryover.liveTerminal === kept)
        XCTAssertEqual(releases, 0)
    }

    func testTheKeptTerminalIsReleasedWhenTheNewScreenDraws() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var releases = 0
        carryover.keep(live: keptTerminal { releases += 1 })

        connect(a.id, in: harness)

        XCTAssertNotNil(carryover.liveTerminal)
        XCTAssertEqual(releases, 0)

        harness.model.handleReconnectedScreenDrawn(a.id)

        XCTAssertNil(carryover.liveTerminal)
        XCTAssertEqual(releases, 1)
    }

    /// Where the user had scrolled the kept terminal is read as the new screen takes over, before the kept
    /// terminal is released, so the new terminal can open at the same place.
    func testTheKeptScrollPositionsAreReadBeforeTheKeptTerminalIsReleased() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var events: [String] = []
        carryover.keep(live: GhosttyKeptTerminal(
            surfaceLookup: .empty,
            viewport: .empty,
            scrollPositions: {
                events.append("read")
                return [:]
            },
            onRelease: { events.append("released") }
        ))
        connect(a.id, in: harness)
        XCTAssertEqual(events, [])

        harness.model.handleReconnectedScreenDrawn(a.id)

        XCTAssertEqual(events, ["read", "released"])
    }

    /// The kept terminal's runtime is no longer the session's, so it hears of the app leaving and returning
    /// only through the kept terminal; it draws, and so scrolls visibly, only while the app is active.
    func testTheKeptTerminalHearsTheAppLeaveAndReturn() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var activity: [Bool] = []
        carryover.keep(live: GhosttyKeptTerminal(
            surfaceLookup: .empty,
            viewport: .empty,
            onAppActiveChange: { activity.append($0) },
            onRelease: {}
        ))

        harness.model.handleAppLifecyclePhase(.background)
        harness.model.handleAppLifecyclePhase(.active)

        XCTAssertEqual(activity, [false, true])
    }

    func testRestartReleasesTheKeptTerminal() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var releases = 0
        carryover.keep(live: keptTerminal { releases += 1 })

        harness.model.reconnectActiveSession(a.id, source: .restart)

        XCTAssertNil(carryover.liveTerminal)
        XCTAssertEqual(releases, 1)
    }

    func testClosingTheSessionReleasesTheKeptTerminal() async throws {
        let (harness, a, _) = try await connectedPair()
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var releases = 0
        carryover.keep(live: keptTerminal { releases += 1 })

        harness.model.disconnectActiveSession(a.id)

        XCTAssertEqual(releases, 1)
    }

    func testAFailedReconnectReleasesTheKeptTerminal() async throws {
        let (harness, a, _) = try await connectedPair()
        harness.model.reconnectActiveSession(a.id, source: .manualButton)
        let carryover = harness.model.reconnectCarryover(for: a.id)
        var releases = 0
        carryover.keep(live: keptTerminal { releases += 1 })
        let instanceID = try XCTUnwrap(session(a.id, in: harness)?.instanceID)

        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: a.id, instanceID: instanceID,
            state: .disconnected(TerminalDisconnectReason(kind: .authentication, message: "denied")),
            source: .runtime
        ))

        XCTAssertEqual(releases, 1)
    }

    /// A runtime with nothing drawn has no terminal to keep, so the reconnect falls back to the picture, and the
    /// runtime is stopped as before.
    func testARuntimeWithNoPanesKeepsNoLiveTerminal() async throws {
        let (harness, a, _) = try await connectedPair()
        let session = try XCTUnwrap(session(a.id, in: harness))
        let runtime = harness.model.terminalRuntime(for: session)

        XCTAssertNil(runtime.keepScreenForReconnect())
        harness.model.reconnectActiveSession(a.id, source: .transportLoss)

        XCTAssertNil(harness.model.reconnectCarryover(for: a.id).liveTerminal)
    }

    // MARK: Helpers

    private static let lost = TerminalDisconnectReason(kind: .transportIO, message: "closed")
    private static let unknown = TerminalDisconnectReason(kind: .unknown, message: "disconnected")
    private static let unreachable = TerminalDisconnectReason(kind: .serverUnreachable, message: "no route")

    private func report(
        _ state: TerminalRuntimeState,
        _ source: TerminalRuntimeStateUpdateSource,
        _ id: SavedWorkspace.ID,
        _ harness: VoiceMuxRootModelHarness
    ) throws -> ActiveSessionRuntimeTransitionOutcome {
        let instanceID = try XCTUnwrap(session(id, in: harness)?.instanceID)
        return harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: state, source: source
        ))
    }

    /// The new terminal has drawn, but a pane's scrolled-to rows aren't back yet: the last screen stays, and with
    /// it the reconnecting status that shows it, until they are; once they are, the drawn terminal shows.
    func testTheLastScreenStaysWhileTheScrolledToRowsAreAwaited() {
        let connected = TerminalRuntimeState.connected
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                .ready, sessionRuntimeState: connected, hasPriorFrame: true, isAwaitingAnchor: true
            ),
            .reconnecting
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                .ready, sessionRuntimeState: connected, hasPriorFrame: true, isAwaitingAnchor: false
            ),
            .ready
        )
        XCTAssertEqual(
            GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
                .ready, sessionRuntimeState: connected, hasPriorFrame: false, isAwaitingAnchor: true
            ),
            .ready,
            "nothing kept, nothing to hold"
        )
    }

    private func reconnectingOverlay(
        _ id: SavedWorkspace.ID,
        _ harness: VoiceMuxRootModelHarness
    ) -> GhosttyTerminalStatusOverlayProjection {
        GhosttyTerminalPresentationProjector.reconnectingStatusOverlay(
            .starting,
            sessionRuntimeState: session(id, in: harness)?.runtimeState,
            hasPriorFrame: harness.model.reconnectCarryover(for: id).hasFrozenFrame
        )
    }

    private func connectedPair(
        transportFactory: (@Sendable (SessionTarget, TrustedHostStore, VoiceMuxSSHRootService) -> any TmuxControlTransport)? = nil
    ) async throws -> (VoiceMuxRootModelHarness, SavedWorkspace, SavedWorkspace) {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let a = SavedWorkspace(serverID: server.id, sessionName: "a")
        let b = SavedWorkspace(serverID: server.id, sessionName: "b")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [a, b],
            transportFactory: transportFactory,
            composer: GhosttyComposerModel()
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: a.id)
        connect(a.id, in: harness)
        await harness.model.connect(to: b.id)
        connect(b.id, in: harness)
        return (harness, a, b)
    }

    private func connect(_ id: SavedWorkspace.ID, in harness: VoiceMuxRootModelHarness) {
        guard let instanceID = session(id, in: harness)?.instanceID else { return XCTFail("no session") }
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: .connected, source: .readiness
        ))
    }

    private func keptTerminal(onRelease: @escaping () -> Void) -> GhosttyKeptTerminal {
        GhosttyKeptTerminal(surfaceLookup: .empty, viewport: .empty, onRelease: onRelease)
    }

    private func session(_ id: SavedWorkspace.ID, in harness: VoiceMuxRootModelHarness) -> ActiveTerminalSession? {
        harness.model.activeSessions.first { $0.id == id }
    }
}

/// A transport that counts what is written to it.
private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var writes = 0
    var writeCount: Int { lock.withLock { writes } }
    func record() { lock.withLock { writes += 1 } }
}

private final class RecordingTransport: @unchecked Sendable, TmuxControlTransport {
    let counter: WriteCounter
    init(counter: WriteCounter) { self.counter = counter }

    let receivedBytes: AsyncThrowingStream<Data, Error> = AsyncThrowingStream { _ in }

    func prepare() async {}
    func start(initialViewport: TmuxControlViewport?) async throws {}
    func send(_ data: Data) async throws { counter.record() }
    func close(disposition: TmuxControlTransportCloseDisposition) async {}
}
