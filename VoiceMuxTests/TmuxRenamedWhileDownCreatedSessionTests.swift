import Foundation
import XCTest

@testable import VoiceMux

/// A session the app created has no identity from its launch script, which runs before the session exists; the
/// session asks tmux for it once attached. A reconnect after a rename while the link was down falls back to the
/// session by that identity, so the controller a successor walks back to must have it too.
@MainActor
final class TmuxRenamedWhileDownCreatedSessionTests: XCTestCase {
    func testASuccessorFallsBackToTheServerTmuxNamedForACreatedSession() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let notes = SavedWorkspace(serverID: server.id, sessionName: "notes")
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [notes],
            transportFactory: { target, _, _ in
                var tmux = SimulatedTmuxServer(windows: [.init(id: 0, index: 0, name: "window-0", panes: [0])])
                tmux.sessionName = target.workspace.sessionName
                tmux.printsIdentityAtStartup = false
                return SimulatedTmuxControlTransport(server: tmux)
            }
        )
        try await harness.credentialHelper.savePassword("demo-password", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: notes.id)

        let active = try XCTUnwrap(harness.model.activeSessions.first)
        guard case .tmux(let model) = harness.model.terminalRuntime(for: active) else {
            return XCTFail("expected a tmux runtime")
        }
        let tmux = try XCTUnwrap(model.session)
        let deadline = Date().addingTimeInterval(10)
        while tmux.serverIdentity == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(tmux.serverIdentity, SimulatedTmuxServer.identity, "the session never asked tmux")

        let successor = TmuxSessionController(callbacks: .init(), kittyImageSource: tmux.controller)
        XCTAssertEqual(successor.lastAttachedServer(), SimulatedTmuxServer.identity)
        successor.releaseKittyPredecessor()
    }
}
