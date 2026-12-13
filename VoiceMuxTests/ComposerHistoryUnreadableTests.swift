@testable import VoiceMux
import XCTest

/// A history file that can't be read is never written over: one that doesn't decode waits aside, one that
/// doesn't open stays put while saves wait, and a later read puts it back in front of what came since.
@MainActor
final class ComposerHistoryUnreadableTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!

    private var fileURL: URL { directory.appendingPathComponent("history.json") }
    private var asideURL: URL { directory.appendingPathComponent("history.unread.json") }

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ComposerHistoryUnreadableTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "ComposerHistoryUnreadableTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeStore(at directory: URL? = nil) -> ComposerHistoryStore {
        ComposerHistoryStore(
            directory: directory ?? self.directory, defaults: defaults,
            now: { Date(timeIntervalSince1970: 1_796_400_000) }
        )
    }

    private func entry(_ text: String, at seconds: TimeInterval) -> ComposerHistoryEntry {
        ComposerHistoryEntry(
            id: UUID(), text: text, date: Date(timeIntervalSince1970: seconds), target: .agent, outcome: .sent,
            dictated: false
        )
    }

    private func write(_ entries: [ComposerHistoryEntry], to url: URL) throws {
        try JSONEncoder().encode(entries).write(to: url)
    }

    func testAFileThatDoesNotDecodeGoesAsideAndTheNextSaveLeavesIt() throws {
        let bad = Data("not json".utf8)
        try bad.write(to: fileURL)

        let store = makeStore()
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(store.earlierHistoryUnreadable)
        _ = store.recordBeforeSend("git status", target: .agent)

        XCTAssertEqual(try Data(contentsOf: asideURL), bad, "the unreadable history was written over or lost")
        XCTAssertEqual(makeStore().entries.map(\.text), ["git status"], "new messages stopped saving")
        XCTAssertTrue(makeStore().earlierHistoryUnreadable, "a relaunch forgot the earlier history is waiting")
    }

    func testASecondBadFileKeepsTheFirstAsideCopy() throws {
        let first = Data("first bad".utf8)
        try first.write(to: fileURL)
        _ = makeStore()
        try Data("second bad".utf8).write(to: fileURL)

        let store = makeStore()

        XCTAssertEqual(try Data(contentsOf: asideURL), first, "the older history's copy was replaced")
        XCTAssertTrue(store.earlierHistoryUnreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testAFileThatDoesNotOpenStaysAndTryAgainPutsItInFrontOfWhatCameSince() throws {
        let earlier = entry("ls -la", at: 1_796_300_000)
        try write([earlier], to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fileURL.path)

        let store = makeStore()
        XCTAssertTrue(store.earlierHistoryUnreadable)
        _ = store.recordBeforeSend("git status", target: .agent)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        XCTAssertEqual(
            try JSONDecoder().decode([ComposerHistoryEntry].self, from: Data(contentsOf: fileURL)).map(\.text),
            ["ls -la"], "a save wrote over the file it couldn't read"
        )

        store.tryAgain()

        XCTAssertFalse(store.earlierHistoryUnreadable)
        XCTAssertEqual(store.entries.map(\.text), ["ls -la", "git status"])
        XCTAssertEqual(makeStore().entries.map(\.text), ["ls -la", "git status"], "the merge wasn't saved")
    }

    func testAnAsideCopyThatReadsIsMergedOnceEachAndDeleted() throws {
        let shared = entry("make test", at: 1_796_300_000)
        try write([shared, entry("cd api", at: 1_796_300_100)], to: fileURL)
        try write([entry("vim notes", at: 1_796_200_000), shared], to: asideURL)

        let store = makeStore()

        XCTAssertEqual(store.entries.map(\.text), ["vim notes", "make test", "cd api"])
        XCTAssertFalse(store.earlierHistoryUnreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: asideURL.path))
    }

    func testClearHistoryDeletesTheAsideCopy() throws {
        try Data("not json".utf8).write(to: fileURL)
        let store = makeStore()

        store.clearAll()

        XCTAssertFalse(store.earlierHistoryUnreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: asideURL.path))
    }

    func testAFailedSaveIsShownUntilTheNextGoodOne() throws {
        let blocked = directory.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        let store = makeStore(at: blocked)

        _ = store.recordBeforeSend("git status", target: .agent)
        XCTAssertTrue(store.lastSaveFailed)

        try FileManager.default.removeItem(at: blocked)
        store.tryAgain()

        XCTAssertFalse(store.lastSaveFailed)
        XCTAssertEqual(makeStore(at: blocked).entries.map(\.text), ["git status"])
    }

    /// A save that fails leaves the old file on disk; a retry must not read it back over a clear or a delete.
    func testARetryAfterAFailedClearOrDeleteDoesNotBringTheHistoryBack() throws {
        let store = makeStore()
        let kept = store.recordBeforeSend("kept", target: .agent)
        let deleted = store.recordBeforeSend("deleted", target: .agent)
        XCTAssertNotNil(kept)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        store.delete(deleted!)
        XCTAssertTrue(store.lastSaveFailed, "the save didn't fail, so this proves nothing")
        store.tryAgainIfNeeded()
        store.tryAgain()
        XCTAssertEqual(store.entries.map(\.text), ["kept"], "a retry read a deleted message back")

        store.clearAll()
        store.tryAgainIfNeeded()
        store.tryAgain()
        XCTAssertTrue(store.entries.isEmpty, "a retry read a cleared history back")
    }

    func testClearAllOverAFileThatNeverOpenedStaysClearedAfterAFailedSave() throws {
        try write([entry("ls -la", at: 1_796_300_000)], to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: fileURL.path)
        let store = makeStore()
        XCTAssertTrue(store.earlierHistoryUnreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }

        store.clearAll()
        XCTAssertTrue(store.lastSaveFailed, "the save didn't fail, so this proves nothing")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        store.tryAgainIfNeeded()
        store.tryAgain()

        XCTAssertTrue(store.entries.isEmpty, "a retry read the cleared history back")
    }
}
