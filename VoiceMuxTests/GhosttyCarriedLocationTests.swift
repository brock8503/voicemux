import XCTest
@testable import VoiceMux

/// The location bar through a reconnect: the new screen shows the last location it knew until its own is known
/// (the window and the panes' names are in) or the wait for it ends, then follows its own.
@MainActor
final class GhosttyCarriedLocationTests: XCTestCase {
    private let carried = TerminalLocationTitle(session: "work", window: "editor", pane: "claude")
    private let partial = TerminalLocationTitle(session: "work", window: nil, pane: nil)
    private let live = TerminalLocationTitle(session: "work", window: "editor", pane: "vim")

    private func shown(
        _ live: TerminalLocationTitle, known: Bool, waitEnded: Bool = false, carried: TerminalLocationTitle?
    ) -> TerminalLocationTitle {
        GhosttyCarriedLocation.shown(live: live, liveKnown: known, waitEnded: waitEnded, carried: carried)
    }

    func testTheCarriedLocationShowsUntilTheLiveOneIsKnown() {
        XCTAssertEqual(shown(partial, known: false, carried: carried), carried)
        XCTAssertEqual(shown(live, known: true, carried: carried), live)
    }

    func testTheEndOfTheWaitShowsWhateverIsKnown() {
        XCTAssertEqual(shown(partial, known: false, waitEnded: true, carried: carried), partial)
    }

    /// A window switched to while the new terminal still waits for the panes' names is shown at once: the carried
    /// title names a window the terminal is no longer on.
    func testAnotherWindowKnownBeforeTheNamesShowsTheLiveLocation() {
        let otherWindow = TerminalLocationTitle(session: "work", window: "logs", pane: nil)
        XCTAssertEqual(shown(otherWindow, known: false, carried: carried), otherWindow)
        let sameWindow = TerminalLocationTitle(session: "work", window: "editor", pane: nil)
        XCTAssertEqual(shown(sameWindow, known: false, carried: carried), carried, "the same window keeps waiting")
    }

    func testWithNothingCarriedTheLiveLocationShows() {
        XCTAssertEqual(shown(partial, known: false, carried: nil), partial)
    }

    func testTheLiveLocationIsKnownOnceItHasAWindowAndThePanesNames() {
        XCTAssertFalse(GhosttyCarriedLocation.isKnown(partial, hasPaneNames: true))
        XCTAssertFalse(GhosttyCarriedLocation.isKnown(live, hasPaneNames: false))
        XCTAssertTrue(GhosttyCarriedLocation.isKnown(live, hasPaneNames: true))
        let unnamedPane = TerminalLocationTitle(session: "work", window: "editor", pane: nil)
        XCTAssertTrue(GhosttyCarriedLocation.isKnown(unnamedPane, hasPaneNames: true), "a pane tmux has no name for")
    }

    func testTheCarryoverKeepsTheLastKnownLocation() {
        let carryover = GhosttyReconnectCarryover()
        XCTAssertNil(carryover.lastLocation)
        carryover.keepLocation(carried)
        carryover.keepLocation(live)
        XCTAssertEqual(carryover.lastLocation, live)
    }

    func testARestartForgetsTheLastLocation() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "a")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace], composer: GhosttyComposerModel())
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first { $0.id == workspace.id }?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: workspace.id, instanceID: instanceID, state: .connected, source: .readiness
        ))
        let carryover = harness.model.reconnectCarryover(for: workspace.id)
        carryover.keepLocation(live)

        harness.model.reconnectActiveSession(workspace.id, source: .transportLoss)
        XCTAssertEqual(carryover.lastLocation, live, "a reconnect keeps it")
        harness.model.reconnectActiveSession(workspace.id, source: .restart)

        XCTAssertNil(carryover.lastLocation, "a restart's new session starts where tmux puts it")
    }
}
