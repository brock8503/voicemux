import XCTest
@testable import VoiceMux

/// Words dictated over other text joining a pane's own draft (a closed pane's words, or words dictated while the
/// pane's draft couldn't be read): dictation heard after the join can't write over the joined text, which would
/// then be saved over that pane's draft.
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
        let (composer, backend) = makeComposer()
        let persistence = ComposerDraftPersistence(store: store, composer: composer, saveDelay: .seconds(60))
        persistence.setKey(key(pane: 1))
        await dictate("open the", into: composer, backend)

        persistence.setKey(key(pane: 2), leftPaneIsGone: true)
        XCTAssertEqual(composer.draft, "the focused pane's draft\nopen the")
        backend.emit(.hypothesis("open the door"), for: 1)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(composer.draft.hasPrefix("the focused pane's draft\n"), composer.draft)
        persistence.flush()
        XCTAssertTrue(store.load(key(pane: 2))?.hasPrefix("the focused pane's draft\n") == true)
    }

    func testDictationOverAnUnreadDraftDoesNotWriteOverItOnUnlock() async {
        final class Lock: @unchecked Sendable {
            private let lock = NSLock()
            private var locked = false
            var isLocked: Bool {
                get { lock.withLock { locked } }
                set { lock.withLock { locked = newValue } }
            }
        }
        let phone = Lock()
        store.save("the pane's own draft", for: key(pane: 2))
        let lockable = ComposerDraftStore(directory: directory, readFile: { url in
            if phone.isLocked { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
            return try Data(contentsOf: url)
        })
        let center = NotificationCenter()
        let (composer, backend) = makeComposer()
        let persistence = ComposerDraftPersistence(
            store: lockable, composer: composer, saveDelay: .seconds(60), notificationCenter: center
        )
        persistence.setKey(key(pane: 1))
        phone.isLocked = true
        persistence.setKey(key(pane: 2))
        await dictate("open the", into: composer, backend)

        phone.isLocked = false
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertEqual(composer.draft, "the pane's own draft\nopen the")
        backend.emit(.hypothesis("open the door"), for: 1)
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertTrue(composer.draft.hasPrefix("the pane's own draft\n"), composer.draft)
        persistence.flush()
        XCTAssertTrue(store.load(key(pane: 2))?.hasPrefix("the pane's own draft\n") == true)
    }

    private func makeComposer() -> (GhosttyComposerModel, DictationBackendSpy) {
        let backend = DictationBackendSpy()
        let composer = GhosttyComposerModel(
            dictationController: GhosttyComposerDictationController(
                backend: backend,
                authorizationClient: .authorizedForTests
            ),
            history: nil
        )
        return (composer, backend)
    }

    private func dictate(_ words: String, into composer: GhosttyComposerModel, _ backend: DictationBackendSpy) async {
        composer.startDictation()
        backend.emit(.started, for: 1)
        await waitUntil { composer.dictationController.phase == .recording }
        backend.emit(.hypothesis(words), for: 1)
        await waitUntil { composer.draft == words }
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
