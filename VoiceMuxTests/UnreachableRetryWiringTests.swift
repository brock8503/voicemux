import Combine
@testable import VoiceMux
import XCTest

/// The root model times the session on screen that can't reach its server, and only while it's on screen and the
/// app is in the foreground.
@MainActor
final class UnreachableRetryWiringTests: XCTestCase {
    private static let unreachable = TerminalDisconnectReason(kind: .serverUnreachable, message: "no route")

    func testTheSessionOnScreenThatCantReachItsServerIsTimed() async throws {
        let (harness, workspace) = try await connectedHarness()

        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        XCTAssertEqual(harness.model.unreachableRetry.workspaceID, workspace.id)
        XCTAssertTrue(harness.model.unreachableRetry.isWaiting)
    }

    func testGoingToTheBackgroundStopsTheTimer() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        harness.model.handleAppLifecyclePhase(.background)

        XCTAssertFalse(harness.model.unreachableRetry.isWaiting)
    }

    func testLeavingTheScreenStopsTheTimer() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        await harness.model.showLibrary()

        XCTAssertFalse(harness.model.unreachableRetry.isWaiting)
    }

    func testConnectingStopsTheTimer() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        report(.connected, for: workspace.id, in: harness)

        XCTAssertFalse(harness.model.unreachableRetry.isWaiting)
    }

    func testAnotherFailureStopsTheTimer() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        let refused = TerminalDisconnectReason(kind: .authentication, message: "denied")
        report(.disconnected(refused), for: workspace.id, in: harness)

        XCTAssertFalse(harness.model.unreachableRetry.isWaiting)
    }

    func testOfflineTheTimerWaitsForTheNetworkInstead() async throws {
        let (harness, workspace) = try await connectedHarness(network: TestNetworkPath(isUsable: false))

        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        XCTAssertFalse(harness.model.unreachableRetry.isWaiting)
    }

    /// A test's model waits on the test's clock, so its try never lands in a later test's session.
    func testATestsModelIsNotTriedOnTheRealClock() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        try await Task.sleep(for: .milliseconds(2_500))

        let session = try XCTUnwrap(harness.model.activeSessions.first { $0.id == workspace.id })
        XCTAssertEqual(session.runtimeState, .disconnected(Self.unreachable))
    }

    func testTheTimersTryReconnectsTheSession() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        harness.model.retryUnreachableSession(workspace.id)

        let session = try XCTUnwrap(harness.model.activeSessions.first { $0.id == workspace.id })
        XCTAssertEqual(session.runtimeState, .reconnecting(.unreachableRetry))
    }

    func testTheTimersTryKeepsTheCardUp() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)

        harness.model.retryUnreachableSession(workspace.id)

        XCTAssertEqual(harness.model.reconnectCarryovers[workspace.id]?.retryingCard, Self.unreachable)
    }

    func testTryAgainDuringATrySaysReconnecting() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)
        harness.model.retryUnreachableSession(workspace.id)

        harness.model.reconnectActiveSession(workspace.id, source: .manualButton)

        XCTAssertNil(harness.model.reconnectCarryovers[workspace.id]?.retryingCard)
    }

    func testTheCardGoesWhenTheTryConnects() async throws {
        let (harness, workspace) = try await connectedHarness()
        report(.disconnected(Self.unreachable), for: workspace.id, in: harness)
        harness.model.retryUnreachableSession(workspace.id)

        report(.connected, for: workspace.id, in: harness)

        XCTAssertNil(harness.model.reconnectCarryovers[workspace.id]?.retryingCard)
    }

    func testAnUpdateWithNoCardUpLeavesTheScreenAlone() async throws {
        let (harness, workspace) = try await connectedHarness()
        let carryover = harness.model.reconnectCarryover(for: workspace.id)
        var sends = 0
        let watch = carryover.objectWillChange.sink { sends += 1 }

        report(.connected, for: workspace.id, in: harness)

        watch.cancel()
        XCTAssertEqual(sends, 0)
    }

    private func connectedHarness(
        network: TestNetworkPath = TestNetworkPath()
    ) async throws -> (VoiceMuxRootModelHarness, SavedWorkspace) {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "main")
        let harness = makeRootModelHarness(
            servers: [server], workspaces: [workspace], networkPath: network, composer: GhosttyComposerModel()
        )
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        report(.connected, for: workspace.id, in: harness)
        return (harness, workspace)
    }

    private func report(
        _ state: TerminalRuntimeState,
        for id: SavedWorkspace.ID,
        in harness: VoiceMuxRootModelHarness
    ) {
        guard let instanceID = harness.model.activeSessions.first(where: { $0.id == id })?.instanceID else {
            return XCTFail("no session")
        }
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: state, source: .readiness
        ))
    }
}
