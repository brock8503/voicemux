import SwiftUI
import XCTest
@testable import VoiceMux

/// Home's body builds what Home shows, not the pages its server rows and Settings button open. A page built inline
/// reads the root model while Home's body runs, so Home's body would run again whenever what that page reads changes.
@MainActor
final class ConnectionLibraryViewObservationTests: XCTestCase {
    func testATmuxConfigChangeDoesNotRunHomesBodyAgain() async throws {
        let identity = SSHIdentity(name: "Alpha", authenticationKind: .password)
        let server = SavedServer(
            displayName: "Alpha",
            host: "alpha.example.test",
            username: "alpha",
            identityID: identity.id,
            usesTmuxConfig: true
        )
        let harness = makeRootModelHarness(
            servers: [server],
            workspaces: [SavedWorkspace(serverID: server.id, sessionName: "alpha")],
            identities: [identity]
        )
        let model = harness.model
        await model.load()
        model.storeTmuxConfig(.parse(["@voicemux-theme": "mocha"]), serverID: server.id)
        let home = makeHome(model: model)

        let changed = ChangeFlag()
        withObservationTracking { _ = home.body } onChange: { changed.fired = true }
        model.storeTmuxConfig(.parse(["@voicemux-theme": "latte"]), serverID: server.id)

        XCTAssertFalse(changed.fired, "a tmux config change ran Home's body again")
    }

    private func makeHome(model: VoiceMuxRootModel) -> ConnectionLibraryView {
        ConnectionLibraryView(
            snapshot: model.library,
            activeSessions: model.activeSessions,
            discoveries: model.sessionDiscoveries,
            terminalSettings: model.libraryTerminalSettings,
            settingsModel: model,
            shortcutStore: ShortcutStore(repository: FileBackedShortcutRepository(
                rootURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            )),
            presentedServerID: .constant(nil),
            onAddServer: {},
            onAddWorkspace: { _, _ in },
            onEditServer: { _ in },
            onEditWorkspace: { _, _ in },
            onConnect: { _ in },
            onConnectAvailableSession: { _, _ in },
            onRefreshServerSessions: { _ in },
            onTrustDiscoveryHostKey: { _ in },
            onShowActiveSession: { _ in },
            onDisconnectActiveSession: { _ in },
            onDeleteServer: { _ in },
            onDeleteWorkspace: { _ in }
        )
    }
}

/// Set from the observation's change handler, which runs as the change is made, on the main thread here.
private final class ChangeFlag: @unchecked Sendable {
    var fired = false
}
