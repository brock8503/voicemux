import XCTest
@testable import VoiceMux

/// A pane closing while the user dictates into it: its words join the focused pane's own draft, and dictation
/// heard after that can't write over the joined text, which would then be saved over that pane's draft.
@MainActor
final class ComposerDraftClosedPaneDictationTests: XCTestCase {
    private var directory: URL!
    private let serverID = UUID()
    private let tmuxServer = TmuxServerIdentity(serverPID: 4242, sessionID: 3, sessionCreated: 1_765_000_000)

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftClosedPaneDictationTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func key(pane: TmuxPaneID) -> ComposerDraftKey {
        ComposerDraftKey(serverID: serverID, sessionName: "main", tmuxServer: tmuxServer, pane: pane)
    }

    private var store: ComposerDraftStore { ComposerDraftStore(directory: directory) }

    func testDictationInAClosedPaneDoesNotWriteOverTheFocusedPanesDraft() async {
        store.save("the focused pane's draft", for: key(pane: 2))
        let backend = DictationBackendSpy()
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: backend,
                authorizationClient: .authorizedForTests
            ),
            history: nil
        )
        let persistence = ComposerDraftPersistence(store: store, composer: composer, saveDelay: .seconds(60))
        persistence.setKey(key(pane: 1))
        composer.startDictation()
        backend.emit(.started, for: 1)
        await waitUntil { composer.dictationController.phase == .recording }
        backend.emit(.hypothesis("open the"), for: 1)
        await waitUntil { composer.draft == "open the" }

        persistence.setKey(key(pane: 2), leftPaneIsGone: true)
        XCTAssertEqual(composer.draft, "the focused pane's draft\nopen the")
        backend.emit(.hypothesis("open the door"), for: 1)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(composer.draft.hasPrefix("the focused pane's draft\n"), composer.draft)
        persistence.flush()
        XCTAssertTrue(store.load(key(pane: 2))?.hasPrefix("the focused pane's draft\n") == true)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the composer")
    }
}
