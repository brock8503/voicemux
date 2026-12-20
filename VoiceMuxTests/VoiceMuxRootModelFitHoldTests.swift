import XCTest
@testable import VoiceMux

/// A reconnect that finds the window held wider by another client keeps its last screen until the window is back
/// at this client's width, and past the wait's limit lets it go under a veil that stays until the window fits.
@MainActor
final class VoiceMuxRootModelFitHoldTests: XCTestCase {
    func testAWideWindowHoldsTheLastScreenUntilItFits() async throws {
        let fixture = try await reconnectedAtAWideWindow()
        let (harness, id, session) = (fixture.harness, fixture.id, fixture.session)
        let carryover = harness.model.reconnectCarryover(for: id)

        harness.model.handleReconnectedScreenDrawn(id)

        XCTAssertTrue(carryover.isAwaitingFit, "the last screen wasn't held for the window")
        XCTAssertTrue(carryover.hasFrozenFrame, "the last screen gave way while the window was wide")
        session.handleTopology(Self.topology(windowWidth: 50))
        XCTAssertFalse(carryover.isAwaitingFit, "the hold didn't end as the window fit")
        XCTAssertFalse(carryover.hasFrozenFrame, "the last screen stayed once the window fit")
        XCTAssertFalse(carryover.isFitVeiled, "a window that fit in time was veiled")
    }

    func testAWindowHeldWideTooLongIsVeiledUntilItFits() async throws {
        let fixture = try await reconnectedAtAWideWindow()
        let (harness, id, session) = (fixture.harness, fixture.id, fixture.session)
        let carryover = harness.model.reconnectCarryover(for: id)

        harness.model.handleReconnectedScreenDrawn(id)
        try await Task.sleep(for: TmuxScreenFit.limit + .milliseconds(500))

        XCTAssertFalse(carryover.isAwaitingFit)
        XCTAssertFalse(carryover.hasFrozenFrame, "the last screen stayed past the wait's limit")
        XCTAssertTrue(carryover.isFitVeiled, "no veil once the hold ran out")
        session.handleTopology(Self.topology(windowWidth: 50))
        XCTAssertFalse(carryover.isFitVeiled, "the veil stayed once the window fit")
    }

    private struct Fixture {
        let harness: VoiceMuxRootModelHarness
        let id: SavedWorkspace.ID
        let session: TmuxTerminalSession
    }

    /// A connected session whose window another client holds at 158 columns, with this client's 50 sent, and the
    /// reconnect's last screen kept.
    private func reconnectedAtAWideWindow() async throws -> Fixture {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "a")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], composer: GhosttyComposerModel())
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let active = try XCTUnwrap(harness.model.activeSessions.first { $0.id == workspace.id })
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: workspace.id, instanceID: active.instanceID, state: .connected, source: .readiness
        ))
        let runtime = try XCTUnwrap(harness.model.terminalRuntimes[TerminalRuntimeAttemptKey(session: active)])
        guard case .tmux(let model) = runtime else { throw XCTSkip("not a tmux runtime") }
        let session = try XCTUnwrap(model.session, "the runtime has no tmux session")
        session.noteClientSizeSent(.init(cols: 50, rows: 83))
        session.handleTopology(Self.topology(windowWidth: 158))
        harness.model.reconnectCarryover(for: workspace.id)
            .keep(live: GhosttyKeptTerminal(surfaceLookup: .empty, viewport: .empty, onRelease: {}))
        return Fixture(harness: harness, id: workspace.id, session: session)
    }

    private static func topology(windowWidth: UInt32) -> TmuxSessionController.TopologySnapshot {
        TmuxSessionController.TopologySnapshot(
            sessionName: "a",
            windows: [
                TmuxSessionController.WindowInfo(
                    id: 1, name: "claude", active: true, zoomed: false, width: windowWidth, height: 44, activePaneID: 10
                )
            ],
            panes: [
                TmuxSessionController.PaneInfo(
                    id: 10, windowID: 1, x: 0, y: 0, width: windowWidth, height: 44, columns: windowWidth, rows: 44,
                    currentCommand: "", currentPath: "", phase: .live
                )
            ],
            activeWindowID: 1
        )
    }
}
