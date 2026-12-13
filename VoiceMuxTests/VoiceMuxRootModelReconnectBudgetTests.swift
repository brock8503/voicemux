import UIKit
import XCTest
@testable import VoiceMux

/// A reconnect that is still loading can lose its link again, or be detached by another client, before its first
/// frame. Each automatic source then gets a few more tries, not one, before the failure card settles.
@MainActor
final class VoiceMuxRootModelReconnectBudgetTests: XCTestCase {
    private static let lost = TerminalDisconnectReason(kind: .transportIO, message: "closed")

    /// The link drops, its retry starts loading, and the link drops again before the first frame: another retry
    /// comes, and the last screen stays behind it.
    func testASecondDropBeforeTheFirstFrameRetriesAgain() async throws {
        let (harness, workspace) = try await connectedSession()
        let carryover = harness.model.reconnectCarryover(for: workspace.id)
        carryover.keep(UIView())

        guard case .automaticReconnectStarted(.transportLoss, _) = try report(.runtime, workspace.id, harness) else {
            return XCTFail("no first retry")
        }
        let outcome = try report(.runtime, workspace.id, harness)

        guard case .automaticReconnectStarted(.transportLoss, _) = outcome else {
            return XCTFail("expected a second retry, got \(outcome)")
        }
        XCTAssertTrue(carryover.hasFrozenFrame)
    }

    /// The tries are capped: after the cap, nothing more comes, and the failure card settles.
    func testRetriesStopAtTheCapBeforeTheFirstFrame() async throws {
        let (harness, workspace) = try await connectedSession()

        for attempt in 1...ActiveTerminalSession.automaticReconnectTriesBeforeFirstFrame {
            guard case .automaticReconnectStarted = try report(.runtime, workspace.id, harness) else {
                return XCTFail("no retry \(attempt)")
            }
        }
        let outcome = try report(.runtime, workspace.id, harness)

        guard case .automaticReconnectSkipped(.transportLoss, _) = outcome else {
            return XCTFail("expected settled, got \(outcome)")
        }
    }

    /// A drawn first frame earns the full set of tries again.
    func testTheFirstFrameResetsTheTries() async throws {
        let (harness, workspace) = try await connectedSession()
        for _ in 1...ActiveTerminalSession.automaticReconnectTriesBeforeFirstFrame {
            _ = try report(.runtime, workspace.id, harness)
        }

        connect(workspace.id, in: harness)
        let outcome = try report(.runtime, workspace.id, harness)

        guard case .automaticReconnectStarted(.transportLoss, _) = outcome else {
            return XCTFail("expected a retry after the first frame, got \(outcome)")
        }
    }

    private func report(
        _ source: TerminalRuntimeStateUpdateSource,
        _ id: SavedWorkspace.ID,
        _ harness: VoiceMuxRootModelHarness
    ) throws -> ActiveSessionRuntimeTransitionOutcome {
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first { $0.id == id }?.instanceID)
        return harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: .disconnected(Self.lost), source: source
        ))
    }

    private func connectedSession() async throws -> (VoiceMuxRootModelHarness, SavedWorkspace) {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "a")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], composer: GhosttyComposerModel())
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        connect(workspace.id, in: harness)
        harness.model.showActiveSession(workspace.id)
        XCTAssertEqual(harness.model.state, .terminal(workspace.id))
        return (harness, workspace)
    }

    private func connect(_ id: SavedWorkspace.ID, in harness: VoiceMuxRootModelHarness) {
        guard let instanceID = harness.model.activeSessions.first(where: { $0.id == id })?.instanceID else {
            return XCTFail("no session")
        }
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: .connected, source: .readiness
        ))
    }
}

/// Fails the session's automatic retries for `source` until it has none left, as a reconnect that keeps losing its
/// link before its first frame does; `used` is how many it has made already.
@MainActor
func useUpAutomaticReconnectTries(
    _ id: SavedWorkspace.ID, _ harness: VoiceMuxRootModelHarness, reason: TerminalDisconnectReason, used: Int = 1
) throws {
    for attempt in (used + 1)...ActiveTerminalSession.automaticReconnectTriesBeforeFirstFrame {
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first { $0.id == id }?.instanceID)
        let outcome = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: id, instanceID: instanceID, state: .disconnected(reason), source: .runtime
        ))
        guard case .automaticReconnectStarted = outcome else { return XCTFail("no retry \(attempt), got \(outcome)") }
    }
}
