import UIKit
import XCTest
@testable import VoiceMux

/// A reconnect that stops for the user to act (the server's key changed, or its sign-in was refused) keeps the last
/// screen and location behind its card, so the user keeps their place while they decide.
@MainActor
final class LastScreenBehindFailureTests: XCTestCase {
    func testASignInRefusedReconnectKeepsTheLastScreen() async throws {
        let (harness, carryover) = try await carryoverAfterFailing(with: .authentication)
        XCTAssertTrue(carryover.hasFrozenFrame, "a refused sign-in dropped the last screen")
        withExtendedLifetime(harness) {}
    }

    func testAChangedHostKeyKeepsTheLastScreen() async throws {
        let (harness, carryover) = try await carryoverAfterFailing(with: .hostKey)
        XCTAssertTrue(carryover.hasFrozenFrame, "a changed host key dropped the last screen")
        withExtendedLifetime(harness) {}
    }

    /// Behind the card the kept live terminal gives way to a still of it, so nothing draws a screen that won't
    /// move while the card waits.
    func testAKeptLiveTerminalBehindTheCardBecomesAStill() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let shown = UIView(frame: window.bounds)
        window.addSubview(shown)
        var releases = 0
        // A test host draws nothing for the render server to copy, so the still is stood in for.
        let terminal = GhosttyKeptTerminal(
            surfaceLookup: .empty, viewport: .empty, takeStill: { _ in UIView() }, onRelease: { releases += 1 }
        )
        terminal.shownView = shown

        let (harness, carryover) = try await carryoverAfterFailing(with: .hostKey) { $0.keep(live: terminal) }

        XCTAssertNil(carryover.liveTerminal, "the live terminal stayed up behind the card")
        XCTAssertNotNil(carryover.frozenFrame, "no still of the last screen behind the card")
        XCTAssertEqual(releases, 1)
        withExtendedLifetime(harness) {}
    }

    /// A kept terminal that isn't on screen gives no still, so its last screen goes, as for any other failure.
    func testAKeptLiveTerminalOffScreenLeavesNoLastScreenBehindTheCard() async throws {
        var releases = 0
        let terminal = GhosttyKeptTerminal(surfaceLookup: .empty, viewport: .empty) { releases += 1 }
        terminal.shownView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))

        let (harness, carryover) = try await carryoverAfterFailing(with: .authentication) { $0.keep(live: terminal) }

        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertEqual(releases, 1)
        withExtendedLifetime(harness) {}
    }

    /// With the app not active no still can be taken, so the kept terminal's last screen goes, as for any other
    /// failure.
    func testAKeptLiveTerminalWithTheAppInTheBackgroundLeavesNoLastScreenBehindTheCard() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let shown = UIView(frame: window.bounds)
        window.addSubview(shown)
        var releases = 0
        let terminal = GhosttyKeptTerminal(surfaceLookup: .empty, viewport: .empty) { releases += 1 }
        terminal.shownView = shown

        let (harness, carryover) = try await carryoverAfterFailing(
            with: .hostKey, keeping: { $0.keep(live: terminal) }, phase: .background
        )

        XCTAssertFalse(carryover.hasFrozenFrame)
        XCTAssertEqual(releases, 1)
        withExtendedLifetime(harness) {}
    }

    func testAFailureThatWaitsForNoOneStillDropsTheLastScreen() async throws {
        let (harness, carryover) = try await carryoverAfterFailing(with: .profile)
        XCTAssertFalse(carryover.hasFrozenFrame)
        withExtendedLifetime(harness) {}
    }

    func testTheLastScreenShowsBehindOnlyTheCardsThatWaitForTheUser() {
        func behind(_ kind: TerminalDisconnectReason.Kind?) -> Bool {
            GhosttyTerminalPresentationProjector.showsLastScreenBehind(
                .failed(message: "m", reason: kind.map { TerminalDisconnectReason(kind: $0, message: "m") })
            )
        }
        XCTAssertTrue(behind(.hostKey))
        XCTAssertTrue(behind(.authentication))
        XCTAssertFalse(behind(.serverUnreachable))
        XCTAssertFalse(behind(.sessionEnded))
        XCTAssertFalse(behind(nil))
        XCTAssertFalse(GhosttyTerminalPresentationProjector.showsLastScreenBehind(.reconnecting))
        XCTAssertFalse(GhosttyTerminalPresentationProjector.showsLastScreenBehind(.ready))
    }

    func testTheCarriedLocationStaysWhileTheLastScreenShowsBehindACard() {
        typealias Location = GhosttyCarriedLocation
        XCTAssertFalse(Location.isWaitOver(timedOut: true, namesUnreadable: true, lastScreenBehindCard: true))
        XCTAssertTrue(Location.isWaitOver(timedOut: true, namesUnreadable: false, lastScreenBehindCard: false))
        XCTAssertTrue(Location.isWaitOver(timedOut: false, namesUnreadable: true, lastScreenBehindCard: false))
        XCTAssertFalse(Location.isWaitOver(timedOut: false, namesUnreadable: false, lastScreenBehindCard: false))
    }

    /// A session on screen that reconnects, keeps its last screen, then settles failed with `kind`. The harness
    /// comes back too: the root's teardown drops the last screen.
    private func carryoverAfterFailing(
        with kind: TerminalDisconnectReason.Kind,
        keeping keep: (GhosttyReconnectCarryover) -> Void = { $0.keep(UIView()) },
        phase: GhosttyAppLifecyclePhase = .active
    ) async throws -> (VoiceMuxRootModelHarness, GhosttyReconnectCarryover) {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "a")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], composer: GhosttyComposerModel())
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        harness.model.handleAppLifecyclePhase(phase)
        await harness.model.connect(to: workspace.id)
        try report(.connected, for: workspace.id, in: harness, source: .readiness)
        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)
        let carryover = harness.model.reconnectCarryover(for: workspace.id)
        keep(carryover)
        try report(.disconnected(TerminalDisconnectReason(kind: kind, message: "m")), for: workspace.id, in: harness)
        return (harness, carryover)
    }

    private func report(
        _ state: TerminalRuntimeState, for id: SavedWorkspace.ID, in harness: VoiceMuxRootModelHarness,
        source: TerminalRuntimeStateUpdateSource = .runtime
    ) throws {
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first { $0.id == id }?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: state, source: source
        ))
    }
}
