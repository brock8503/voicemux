import XCTest
@testable import VoiceMux

/// tmux renamed the open session from another client. The open session's target takes the new name at once, before
/// any save, so a reconnect tmux ends the client for straight after reattaches by it; its saved workspace takes it too.
@MainActor
final class VoiceMuxRootModelOutsideRenameTests: XCTestCase {
    func testAnOutsideRenameIsWhatAReconnectAttachesTo() async throws {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "main")
        let harness = makeRootModelHarness(servers: [server], workspaces: [workspace])
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: workspace.id)
        let active = try XCTUnwrap(harness.model.activeSessions.first { $0.id == workspace.id })
        guard case .tmux(let screen) = harness.model.terminalRuntime(for: active) else { return XCTFail("not tmux") }

        screen.onSessionRenamed?("laptop work")
        // No await: the reconnect may follow on main straight away.
        XCTAssertEqual(
            harness.model.activeSessions.first { $0.id == workspace.id }?.target.workspace.sessionName, "laptop work"
        )
        harness.model.reconnectActiveSession(workspace.id, source: .transportLoss)
        XCTAssertEqual(
            harness.model.activeSessions.first { $0.id == workspace.id }?.target.workspace.sessionName, "laptop work",
            "the reconnect went back to the old name"
        )

        for _ in 0..<200 where harness.model.library.workspace(id: workspace.id)?.sessionName != "laptop work" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(harness.model.library.workspace(id: workspace.id)?.sessionName, "laptop work")
        let saved = try await harness.profileRepository.loadSnapshot()
        XCTAssertEqual(saved.workspace(id: workspace.id)?.sessionName, "laptop work")
    }
}
