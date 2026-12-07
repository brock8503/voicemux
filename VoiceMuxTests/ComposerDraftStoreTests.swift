import Foundation
import UIKit
import XCTest

@testable import VoiceMux

/// The composer's draft kept on the phone across launches: one protected file per pane, under a folder per saved
/// server, text only, dropped once sent, cleared or old.
final class ComposerDraftStoreTests: XCTestCase {
    private var directory: URL!
    private var clock: TestClock!
    private let serverID = UUID()
    private let tmuxServer = TmuxServerIdentity(serverPID: 4242, sessionID: 3, sessionCreated: 1_765_000_000)

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_796_400_000)
        var now: Date { lock.withLock { date } }
        func advance(_ interval: TimeInterval) { lock.withLock { date += interval } }
    }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftStoreTests-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore(
        logger: VoiceMuxLogger = .shared,
        readFile: (@Sendable (URL) throws -> Data)? = nil
    ) -> ComposerDraftStore {
        let clock = clock!
        return ComposerDraftStore(
            directory: directory, logger: logger, now: { clock.now },
            readFile: readFile ?? { try Data(contentsOf: $0) }
        )
    }

    private func makeLogger() -> (VoiceMuxLogger, VoiceMuxLogStore, URL) {
        let logs = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftStoreTests-logs-\(UUID().uuidString)", isDirectory: true)
        let logStore = VoiceMuxLogStore(directory: logs)
        return (VoiceMuxLogger(store: logStore, subsystem: "voicemux.tests"), logStore, logs)
    }

    private func logText(_ store: VoiceMuxLogStore) -> String {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    /// What a read of a protected file gives while the phone is locked.
    private static let lockedRead: @Sendable (URL) throws -> Data = { _ in
        throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
    }

    private func key(pane: TmuxPaneID = 1, session: String = "main", server: UUID? = nil,
                     tmux: TmuxServerIdentity? = nil) -> ComposerDraftKey {
        ComposerDraftKey(serverID: server ?? serverID, sessionName: session, tmuxServer: tmux ?? tmuxServer, pane: pane)
    }

    private func draftFiles() -> [URL] {
        let all = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        return (all ?? []).filter { $0.pathExtension == "json" }
    }

    func testPolicyIsSevenDaysAndTextOnly() {
        XCTAssertEqual(ComposerDraftStore.Policy.expiry, 7 * 24 * 3600)
        XCTAssertFalse(ComposerDraftStore.Policy.keepsAttachments)
    }

    func testADraftComesBackForItsPaneOnly() throws {
        let store = makeStore()
        store.save("git commit -m 'wip'", for: key())
        XCTAssertEqual(makeStore().load(key()), "git commit -m 'wip'")
        XCTAssertNil(store.load(key(pane: 2)))
        XCTAssertNil(store.load(key(session: "other")))
        XCTAssertNil(store.load(key(server: UUID())))

        // The file holds the text and when it was saved, nothing else.
        let file = try XCTUnwrap(draftFiles().first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["text", "savedAt"])
    }

    /// The file and folder names are digests: no server, session or pane name and no text reach the disk's names.
    func testNamesOnDiskAreDigests() throws {
        let store = makeStore()
        store.save("hello", for: key(session: "secret-session"))
        let file = try XCTUnwrap(draftFiles().first)
        let relative = file.path.replacingOccurrences(of: directory.resolvingSymlinksInPath().path, with: "")
            .replacingOccurrences(of: directory.path, with: "")
        let parts = relative.split(separator: "/")
        XCTAssertEqual(parts.count, 2, relative)
        XCTAssertEqual(parts[0].count, 64, relative)
        XCTAssertEqual(parts[1], Substring(key(session: "secret-session").fileName + ".json"))
        XCTAssertEqual(key().fileName.count, 64)
        XCTAssertFalse(relative.contains("secret-session") || relative.contains(serverID.uuidString), relative)
    }

    /// tmux numbers panes from the start again after its server restarts, so a new pane can get an old pane's id
    /// in a session of the same name. The tmux server's pid and the session's id and creation time are in the key,
    /// so the old draft never lands in the new pane.
    func testAReusedPaneIDAfterATmuxRestartDoesNotGetTheOldDraft() {
        let store = makeStore()
        store.save("for the old pane", for: key(pane: 0))
        let restarted = TmuxServerIdentity(serverPID: 5151, sessionID: 0, sessionCreated: 1_765_100_000)
        XCTAssertNil(store.load(key(pane: 0, tmux: restarted)))
        // The session made again in the same server: a new id and creation time.
        let remade = TmuxServerIdentity(serverPID: 4242, sessionID: 9, sessionCreated: 1_765_000_500)
        XCTAssertNil(store.load(key(pane: 0, tmux: remade)))
        XCTAssertEqual(store.load(key(pane: 0)), "for the old pane")
    }

    func testFilesAreWrittenAtomicallyWithProtectionUnlessOpen() throws {
        XCTAssertTrue(ComposerDraftStore.writeOptions.contains(.atomic))
        XCTAssertTrue(ComposerDraftStore.writeOptions.contains(.completeFileProtectionUnlessOpen))
        makeStore().save("protected", for: key())
#if !targetEnvironment(simulator)
        let file = try XCTUnwrap(draftFiles().first)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .completeUnlessOpen)
#endif
        XCTAssertFalse(ComposerDraftStore.defaultDirectory.path.hasPrefix(VoiceMuxLogStore.defaultDirectory.path))
        XCTAssertEqual(ComposerDraftStore.defaultDirectory.lastPathComponent, "ComposerDrafts")
    }

    func testTheFolderIsExcludedFromBackup() throws {
        makeStore().save("not backed up", for: key())
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testSavingEmptyTextOrDeletingRemovesTheFile() {
        let store = makeStore()
        store.save("one", for: key())
        store.save("", for: key())
        XCTAssertNil(store.load(key()))
        XCTAssertEqual(draftFiles(), [])

        store.save("two", for: key())
        store.delete(key())
        XCTAssertNil(store.load(key()))
        XCTAssertEqual(draftFiles(), [])
    }

    func testADraftOlderThanTheExpiryIsDroppedOnLoad() {
        let store = makeStore()
        store.save("fresh enough", for: key())
        clock.advance(ComposerDraftStore.Policy.expiry - 60)
        XCTAssertEqual(store.load(key()), "fresh enough")
        clock.advance(120)
        XCTAssertNil(store.load(key()))
        XCTAssertEqual(draftFiles(), [], "the old file wasn't deleted")
    }

    func testPruningDropsOnlyOldDrafts() {
        let store = makeStore()
        store.save("old", for: key(pane: 1))
        clock.advance(ComposerDraftStore.Policy.expiry - 3600)
        store.save("new", for: key(pane: 2))
        clock.advance(7200)
        store.pruneExpired()
        XCTAssertEqual(draftFiles().count, 1)
        XCTAssertEqual(store.load(key(pane: 2)), "new")
    }

    func testAFileThatIsNotADraftIsDroppedAndLogged() throws {
        let (logger, logStore, logs) = makeLogger()
        defer { try? FileManager.default.removeItem(at: logs) }
        let store = makeStore(logger: logger)
        store.save("x", for: key())
        let file = try XCTUnwrap(draftFiles().first)
        try Data("not json".utf8).write(to: file)
        XCTAssertNil(store.load(key()))
        XCTAssertEqual(draftFiles(), [])
        let line = try XCTUnwrap(logText(logStore).split(separator: "\n").first { $0.contains("draftLoadFailed") })
        XCTAssertTrue(line.contains("reason=decode") && line.contains("error_domain=") && line.contains("error_code="),
                      String(line))
    }

    /// A locked phone can't read a protected file: the draft is kept for a later read, and the failure is logged.
    func testAFileThatCantBeReadNowIsKeptAndLogged() throws {
        let (logger, logStore, logs) = makeLogger()
        defer { try? FileManager.default.removeItem(at: logs) }
        makeStore().save("written before the lock", for: key())
        let locked = makeStore(logger: logger, readFile: Self.lockedRead)
        XCTAssertNil(locked.load(key()))
        locked.pruneExpired()
        XCTAssertEqual(draftFiles().count, 1, "a draft that couldn't be read was deleted")
        XCTAssertEqual(makeStore().load(key()), "written before the lock")
        let line = try XCTUnwrap(logText(logStore).split(separator: "\n").first { $0.contains("draftLoadFailed") })
        XCTAssertTrue(line.contains("reason=read") && line.contains("error_domain=NSCocoaErrorDomain")
                      && line.contains("error_code=\(NSFileReadNoPermissionError)"), String(line))
    }

    func testADeleteThatFailsIsLogged() throws {
        let (logger, logStore, logs) = makeLogger()
        defer { try? FileManager.default.removeItem(at: logs) }
        let store = makeStore(logger: logger)
        store.save("x", for: key())
        let folder = try XCTUnwrap(draftFiles().first).deletingLastPathComponent()
        // A folder whose entries can't be removed.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        store.delete(key())
        store.dropServer(serverID)
        XCTAssertEqual(draftFiles().count, 1)
        let lines = logText(logStore).split(separator: "\n").filter { $0.contains("draftDeleteFailed") }
        XCTAssertGreaterThanOrEqual(lines.count, 1, logText(logStore))
        XCTAssertTrue(lines.allSatisfy { $0.contains("error_domain=") && $0.contains("error_code=") })
    }

    /// Deleting what is already gone is not a failure.
    func testDeletingNothingLogsNothing() {
        let (logger, logStore, logs) = makeLogger()
        defer { try? FileManager.default.removeItem(at: logs) }
        let store = makeStore(logger: logger)
        store.delete(key())
        store.dropServer(serverID)
        store.dropAll()
        XCTAssertFalse(logText(logStore).contains("draftDeleteFailed"))
    }

    func testDroppingAServerDeletesOnlyItsDrafts() {
        let store = makeStore()
        let other = UUID()
        store.save("mine", for: key(pane: 1))
        store.save("mine too", for: key(pane: 2, session: "logs"))
        store.save("theirs", for: key(server: other))
        store.dropServer(serverID)
        XCTAssertNil(store.load(key(pane: 1)))
        XCTAssertNil(store.load(key(pane: 2, session: "logs")))
        XCTAssertEqual(store.load(key(server: other)), "theirs")
    }

    func testDropAllDeletesEverything() {
        let store = makeStore()
        store.save("a", for: key(pane: 1))
        store.save("b", for: key(server: UUID()))
        store.dropAll()
        XCTAssertEqual(draftFiles(), [])
    }

    /// Saves, restores and failures are logged by name with a byte count and the error's domain and code; never the
    /// text, the key, the file's path or a server, session or pane name.
    func testTheTextKeyAndNamesAreNeverLogged() throws {
        let logs = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftStoreTests-logs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let logStore = VoiceMuxLogStore(directory: logs)
        let logger = VoiceMuxLogger(store: logStore, subsystem: "voicemux.tests")
        let secret = "do not log this draft"
        let draftKey = key(session: "secret-session")

        makeStore(logger: logger).save(secret, for: draftKey)
        // A locked read, a corrupt file and a delete that fails log too.
        XCTAssertNil(makeStore(logger: logger, readFile: Self.lockedRead).load(draftKey))
        let file = try XCTUnwrap(draftFiles().first)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        makeStore(logger: logger).dropServer(serverID)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try Data(secret.utf8).write(to: file)
        XCTAssertNil(makeStore(logger: logger).load(draftKey))
        // A file where the folder should be makes the next save fail.
        try FileManager.default.removeItem(at: directory)
        try Data("x".utf8).write(to: directory)
        makeStore(logger: logger).save(secret, for: draftKey)
        logStore.flush()

        let text = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let saved = try XCTUnwrap(text.split(separator: "\n").first { $0.contains("draftSaved") }, text)
        XCTAssertTrue(saved.contains("bytes=\(secret.utf8.count)"), String(saved))
        let failed = try XCTUnwrap(text.split(separator: "\n").first { $0.contains("draftSaveFailed") }, text)
        XCTAssertTrue(failed.contains(" error ") && failed.contains("error_domain=") && failed.contains("error_code="),
                      String(failed))
        XCTAssertTrue(failed.contains("bytes=\(secret.utf8.count)"), String(failed))
        XCTAssertTrue(text.contains("reason=read") && text.contains("reason=decode"), text)
        XCTAssertTrue(text.contains("draftDeleteFailed"), text)
        for forbidden in [secret, "secret-session", serverID.uuidString, draftKey.fileName, directory.lastPathComponent] {
            XCTAssertFalse(text.contains(forbidden), "\(forbidden) was logged: \(text)")
        }
    }
}

/// Follows the pane on screen: saves the composer's draft for it after a pause in typing and on going to the
/// background, puts it back for that pane in a later launch, and deletes it once sent, cleared or emptied.
@MainActor
final class ComposerDraftPersistenceTests: XCTestCase {
    private var directory: URL!
    private let serverID = UUID()
    private let tmuxServer = TmuxServerIdentity(serverPID: 4242, sessionID: 3, sessionCreated: 1_765_000_000)

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftPersistenceTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func key(pane: TmuxPaneID = 1, tmux: TmuxServerIdentity? = nil) -> ComposerDraftKey {
        ComposerDraftKey(serverID: serverID, sessionName: "main", tmuxServer: tmux ?? tmuxServer, pane: pane)
    }

    private var store: ComposerDraftStore { ComposerDraftStore(directory: directory) }

    private func makePersistence(
        composer: GhosttyComposerModel = GhosttyComposerModel(history: nil),
        saveDelay: Duration = .seconds(60)
    ) -> (ComposerDraftPersistence, GhosttyComposerModel) {
        (ComposerDraftPersistence(store: store, composer: composer, saveDelay: saveDelay), composer)
    }

    func testADraftIsSavedAfterAPauseInTyping() async throws {
        let (persistence, composer) = makePersistence(saveDelay: .milliseconds(50))
        persistence.setKey(key())
        composer.draft = "ls -"
        composer.draft = "ls -la"
        persistence.waitForWrites()
        XCTAssertNil(store.load(key()), "saved before the pause")
        try await Task.sleep(for: .milliseconds(300))
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key()), "ls -la")
    }

    func testGoingToTheBackgroundSavesAtOnce() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key())
        composer.draft = "half written"
        persistence.flush()
        XCTAssertEqual(store.load(key()), "half written")
    }

    /// A relaunch: a new composer, empty, shows the pane's saved draft once that pane is on screen.
    func testANewLaunchRestoresTheDraftForThePane() {
        let (first, composer) = makePersistence()
        first.setKey(key())
        composer.draft = "kept across launches"
        first.flush()

        let (relaunched, fresh) = makePersistence()
        XCTAssertEqual(fresh.draft, "")
        relaunched.setKey(nil)
        XCTAssertEqual(fresh.draft, "")
        relaunched.setKey(key())
        XCTAssertEqual(fresh.draft, "kept across launches")
    }

    func testAReusedPaneIDInTheSameSessionDoesNotRestoreAStaleDraft() {
        let (first, composer) = makePersistence()
        first.setKey(key(pane: 0))
        composer.draft = "for the pane before tmux restarted"
        first.flush()

        let (relaunched, fresh) = makePersistence()
        let restarted = TmuxServerIdentity(serverPID: 5151, sessionID: 3, sessionCreated: 1_765_200_000)
        relaunched.setKey(key(pane: 0, tmux: restarted))
        XCTAssertEqual(fresh.draft, "", "an old draft went into a new pane")
    }

    func testSendingDeletesTheSavedDraft() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key())
        composer.draft = "make test"
        persistence.flush()
        // A send empties the draft once it has gone.
        composer.draft = GhosttyComposerModel.draft("make test", afterSending: "make test")
        persistence.waitForWrites()
        XCTAssertNil(store.load(key()))
    }

    func testClearingDeletesTheSavedDraft() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key())
        composer.draft = "to be cleared"
        persistence.flush()
        composer.clearContent()
        persistence.waitForWrites()
        XCTAssertNil(store.load(key()))
    }

    func testEmptyingByHandBeforeTheSaveLeavesNothing() async throws {
        let (persistence, composer) = makePersistence(saveDelay: .milliseconds(50))
        persistence.setKey(key())
        composer.draft = "x"
        composer.draft = ""
        try await Task.sleep(for: .milliseconds(300))
        persistence.flush()
        XCTAssertNil(store.load(key()))
    }

    /// Each pane keeps its own draft: switching saves the one left, before the pause too, and shows the arriving
    /// pane's, or nothing.
    func testASwitchKeepsTheDraftWithItsPaneAndBringsItBack() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "typed in pane 1"
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "", "pane 1's text followed to pane 2")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 1)), "typed in pane 1")
        XCTAssertNil(store.load(key(pane: 2)))

        persistence.setKey(key(pane: 1))
        XCTAssertEqual(composer.draft, "typed in pane 1")
        persistence.flush()
        XCTAssertNil(store.load(key(pane: 2)), "the empty pane 2 got a draft")
    }

    func testADraftKeptForAnotherPaneShowsOnSwitchingToIt() {
        store.save("waiting in pane 2", for: key(pane: 2))
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        XCTAssertEqual(composer.draft, "")
        composer.draft = "pane 1's"
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "waiting in pane 2")
        persistence.flush()
        // Shown, not written back.
        XCTAssertEqual(store.load(key(pane: 2)), "waiting in pane 2")
        XCTAssertEqual(store.load(key(pane: 1)), "pane 1's")
    }

    /// A send in pane 1 deletes pane 1's draft only. Pane 2 comes on screen while the send is in flight: the switch
    /// waits for it, so what was delivered isn't kept for pane 1, and pane 2's draft is untouched.
    func testASendInOnePaneLeavesAnotherPanesDraftAlone() async {
        store.save("pane 2's own", for: key(pane: 2))
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "make deploy"
        persistence.flush()
        final class Pane { var pastes: [String] = [] }
        let pane = Pane()
        let destination = GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: "main",
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { pane.pastes.append($0); return true },
            sendEnter: { true }
        )
        composer.submit(to: destination)
        XCTAssertTrue(composer.isSubmitting)
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "make deploy", "the switch didn't wait for the send")
        for _ in 0..<400 where composer.draft != "pane 2's own" {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(pane.pastes, ["make deploy"])
        XCTAssertEqual(composer.draft, "pane 2's own")
        persistence.flush()
        XCTAssertNil(store.load(key(pane: 1)), "what was sent is still kept for pane 1")
        XCTAssertEqual(store.load(key(pane: 2)), "pane 2's own")
    }

    /// A reconnect to a restarted tmux server, or a renamed session, is the same pane under a new key: the text on
    /// screen stays, is kept under the new key, and the old key's file goes.
    func testTheSamePaneUnderANewTmuxServerKeepsItsText() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "typed before tmux restarted"
        persistence.flush()
        let restarted = TmuxServerIdentity(serverPID: 5151, sessionID: 1, sessionCreated: 1_765_300_000)
        persistence.setKey(key(pane: 1, tmux: restarted))
        XCTAssertEqual(composer.draft, "typed before tmux restarted", "the reconnect emptied the composer")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 1, tmux: restarted)), "typed before tmux restarted")
        XCTAssertNil(store.load(key(pane: 1)), "the old key's file is still there")
    }

    func testARenamedSessionKeepsItsText() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "typed before the rename"
        let renamed = ComposerDraftKey(serverID: serverID, sessionName: "renamed", tmuxServer: tmuxServer, pane: 1)
        persistence.setKey(renamed)
        XCTAssertEqual(composer.draft, "typed before the rename")
        persistence.flush()
        XCTAssertEqual(store.load(renamed), "typed before the rename")
        XCTAssertNil(store.load(key(pane: 1)))
    }

    /// The pane left is gone (closed, or its program exited): its text stays in the composer and is kept for the
    /// pane now focused, which has no draft of its own.
    func testTextOfAPaneThatIsGoneStaysInTheComposer() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "typed in a pane that closed"
        persistence.setKey(key(pane: 2), leftPaneIsGone: true)
        XCTAssertEqual(composer.draft, "typed in a pane that closed", "the closed pane's text was dropped")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "typed in a pane that closed")
        XCTAssertNil(store.load(key(pane: 1)), "the closed pane's draft is still kept")
    }

    /// When the pane now focused has its own draft, neither is lost: the composer shows that draft, a newline and
    /// the closed pane's text, and keeps the two together for the focused pane.
    func testTextOfAPaneThatIsGoneJoinsAFocusedPanesOwnDraft() {
        store.save("b", for: key(pane: 2))
        let (persistence, composer) = makePersistence()
        persistence.setKey(key(pane: 1))
        composer.draft = "a"
        persistence.setKey(key(pane: 2), leftPaneIsGone: true)
        XCTAssertEqual(composer.draft, "b\na")
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key(pane: 2)), "b\na")
        XCTAssertNil(store.load(key(pane: 1)))
    }

    /// A pane whose draft a locked phone couldn't read shows nothing, and no save overwrites its unread draft;
    /// once the phone unlocks, the draft is read again and shown.
    func testAnUnreadDraftIsNeverOverwrittenAndComesBackOnUnlock() {
        final class Lock: @unchecked Sendable {
            private let lock = NSLock()
            private var locked = false
            var isLocked: Bool {
                get { lock.withLock { locked } }
                set { lock.withLock { locked = newValue } }
            }
        }
        let phone = Lock()
        store.save("written before the lock", for: key(pane: 2))
        let lockable = ComposerDraftStore(directory: directory, readFile: { url in
            if phone.isLocked { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
            return try Data(contentsOf: url)
        })
        let center = NotificationCenter()
        let composer = GhosttyComposerModel(history: nil)
        let persistence = ComposerDraftPersistence(
            store: lockable, composer: composer, saveDelay: .seconds(60), notificationCenter: center
        )
        persistence.setKey(key(pane: 1))
        phone.isLocked = true
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "")
        composer.draft = "typed while it couldn't be read"
        persistence.flush()
        composer.draft = ""
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "written before the lock", "a save overwrote the unread draft")

        phone.isLocked = false
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertEqual(composer.draft, "written before the lock")
    }

    /// Text typed in a pane whose draft couldn't be read joins that draft once it can be: the draft, a newline,
    /// then what was typed, kept together.
    func testTextTypedOverAnUnreadDraftJoinsItOnUnlock() {
        final class Lock: @unchecked Sendable {
            private let lock = NSLock()
            private var locked = false
            var isLocked: Bool {
                get { lock.withLock { locked } }
                set { lock.withLock { locked = newValue } }
            }
        }
        let phone = Lock()
        store.save("b", for: key(pane: 2))
        let lockable = ComposerDraftStore(directory: directory, readFile: { url in
            if phone.isLocked { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
            return try Data(contentsOf: url)
        })
        let center = NotificationCenter()
        let composer = GhosttyComposerModel(history: nil)
        let persistence = ComposerDraftPersistence(
            store: lockable, composer: composer, saveDelay: .seconds(60), notificationCenter: center
        )
        persistence.setKey(key(pane: 1))
        phone.isLocked = true
        persistence.setKey(key(pane: 2))
        composer.draft = "typed"
        phone.isLocked = false
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        XCTAssertEqual(composer.draft, "b\ntyped")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b\ntyped")
    }

    /// A phone that can be locked so the store can't read pane 2's draft "b", with pane 2 on screen while locked.
    private final class LockablePhone: @unchecked Sendable {
        private let lock = NSLock()
        private var locked = false
        var isLocked: Bool {
            get { lock.withLock { locked } }
            set { lock.withLock { locked = newValue } }
        }
    }

    private func makeLockedOnPane2() -> (ComposerDraftPersistence, GhosttyComposerModel, LockablePhone) {
        let phone = LockablePhone()
        store.save("b", for: key(pane: 2))
        let lockable = ComposerDraftStore(directory: directory, readFile: { url in
            if phone.isLocked { throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) }
            return try Data(contentsOf: url)
        })
        let composer = GhosttyComposerModel(history: nil)
        let persistence = ComposerDraftPersistence(
            store: lockable, composer: composer, saveDelay: .seconds(60), notificationCenter: NotificationCenter()
        )
        persistence.setKey(key(pane: 1))
        phone.isLocked = true
        persistence.setKey(key(pane: 2))
        return (persistence, composer, phone)
    }

    private func nextTurns() async {
        for _ in 0..<5 { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Text typed over an unread draft and then cleared once the draft can be read: what was cleared is gone, the
    /// pane's own draft stays on disk alone and comes back in the emptied composer.
    func testAClearOverADraftReadableAgainKeepsOnlyThatDraft() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "typed then cleared"
        phone.isLocked = false
        composer.clearContent()
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key(pane: 2)), "b", "the cleared text was kept")
        await nextTurns()
        XCTAssertEqual(composer.draft, "b")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b")
    }

    /// The same for a send: what was delivered isn't kept, and the pane's own draft comes back.
    func testASendOverADraftReadableAgainKeepsOnlyThatDraft() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "make deploy"
        phone.isLocked = false
        final class Pane { var pastes: [String] = [] }
        let pane = Pane()
        let destination = GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: "main",
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { pane.pastes.append($0); return true },
            sendEnter: { true }
        )
        composer.submit(to: destination)
        for _ in 0..<400 where composer.isSubmitting || composer.draft == "make deploy" {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await nextTurns()
        XCTAssertEqual(pane.pastes, ["make deploy"])
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key(pane: 2)), "b", "the sent text was kept")
        XCTAssertEqual(composer.draft, "b")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b")
    }

    /// A send over a draft readable again, with a switch held back until it ends: the switch runs before the draft
    /// comes back on screen, and must not delete it. It shows on coming back.
    func testASendWithAHeldSwitchKeepsADraftReadableAgain() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "make deploy"
        phone.isLocked = false
        let destination = GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: "main",
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { _ in true },
            sendEnter: { true }
        )
        composer.submit(to: destination)
        persistence.setKey(key(pane: 3))
        for _ in 0..<400 where persistence.currentKey != key(pane: 3) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await nextTurns()
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key(pane: 2)), "b", "the send's switch deleted the pane's own draft")
        XCTAssertEqual(composer.draft, "")
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "b")
    }

    /// The same for a clear followed by a switch in the same turn.
    func testAClearThenASwitchInTheSameTurnKeepsADraftReadableAgain() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "typed then cleared"
        phone.isLocked = false
        composer.clearContent()
        persistence.setKey(key(pane: 3))
        await nextTurns()
        persistence.waitForWrites()
        XCTAssertEqual(store.load(key(pane: 2)), "b", "the switch deleted the pane's own draft")
        XCTAssertEqual(composer.draft, "")
        persistence.setKey(key(pane: 2))
        XCTAssertEqual(composer.draft, "b")
    }

    /// Away and back before the run loop turns: the pane's own draft shows once.
    func testAwayAndBackBeforeTheTurnShowsTheDraftOnce() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "typed then cleared"
        phone.isLocked = false
        composer.clearContent()
        persistence.setKey(key(pane: 3))
        persistence.setKey(key(pane: 2))
        await nextTurns()
        XCTAssertEqual(composer.draft, "b")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b")
    }

    /// Text typed over an unread draft and saved once the draft can be read joins it once: the draft, a newline,
    /// then the typed text.
    func testASaveOverADraftReadableAgainJoinsItOnce() async {
        let (persistence, composer, phone) = makeLockedOnPane2()
        composer.draft = "typed"
        phone.isLocked = false
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b\ntyped")
        await nextTurns()
        XCTAssertEqual(composer.draft, "b\ntyped")
        persistence.flush()
        XCTAssertEqual(store.load(key(pane: 2)), "b\ntyped")
    }

    /// Edits while no pane is on screen (reconnecting, or the library) belong to the pane last shown.
    func testAClearWhileNoPaneIsShownStillDeletesTheDraft() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key())
        composer.draft = "sent while reconnecting"
        persistence.flush()
        persistence.setKey(nil)
        composer.clearContent()
        persistence.setKey(key())
        persistence.waitForWrites()
        XCTAssertEqual(composer.draft, "")
        XCTAssertNil(store.load(key()))
    }

    func testRemovingTheServerDeletesItsDrafts() {
        let (persistence, composer) = makePersistence()
        persistence.setKey(key())
        composer.draft = "on a server about to go"
        persistence.flush()
        persistence.dropServer(serverID)
        persistence.waitForWrites()
        XCTAssertNil(store.load(key()))
        // Nothing is written back for the removed server.
        persistence.flush()
        XCTAssertNil(store.load(key()))
    }

    func testOldDraftsArePrunedAtLaunch() throws {
        let past = ComposerDraftStore(directory: directory, now: { Date().addingTimeInterval(-ComposerDraftStore.Policy.expiry - 60) })
        past.save("stale", for: key())
        let (persistence, _) = makePersistence()
        persistence.waitForWrites()
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        XCTAssertEqual((files ?? []).filter { $0.pathExtension == "json" }, [])
    }

    /// The restore is logged by name only.
    func testARestoreIsLoggedWithoutItsText() throws {
        let logs = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerDraftPersistenceTests-logs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let logStore = VoiceMuxLogStore(directory: logs)
        let logger = VoiceMuxLogger(store: logStore, subsystem: "voicemux.tests")
        store.save("restored but never logged", for: key())
        let composer = GhosttyComposerModel(history: nil)
        let persistence = ComposerDraftPersistence(
            store: ComposerDraftStore(directory: directory, logger: logger), composer: composer, logger: logger
        )
        persistence.setKey(key())
        XCTAssertEqual(composer.draft, "restored but never logged")
        logStore.flush()
        let text = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(text.contains("draftRestored"), text)
        XCTAssertFalse(text.contains("restored but never logged"), text)
        XCTAssertFalse(text.contains(key().fileName), text)
    }
}
