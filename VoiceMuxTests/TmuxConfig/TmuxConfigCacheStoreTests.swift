import XCTest
@testable import VoiceMux

final class TmuxConfigCacheStoreTests: XCTestCase {
    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private let entry = TmuxConfigCacheEntry(
        options: ["@voicemux-font-size": "14", "@voicemux-theme": "dark"],
        readAt: Date(timeIntervalSince1970: 1_000)
    )

    func testSaveThenLoadGivesAnEqualEntry() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileBackedTmuxConfigCacheStore(rootURL: root)
        let serverID = UUID()
        await store.save(entry, serverID: serverID)

        let reloaded = FileBackedTmuxConfigCacheStore(rootURL: root)
        let loaded = await reloaded.load(serverID: serverID)
        XCTAssertEqual(loaded, entry)
    }

    func testDeleteThenLoadGivesNil() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileBackedTmuxConfigCacheStore(rootURL: root)
        let serverID = UUID()
        await store.save(entry, serverID: serverID)
        await store.delete(serverID: serverID)
        let loaded = await store.load(serverID: serverID)
        XCTAssertNil(loaded)
    }

    func testEntriesAreKeptPerServer() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileBackedTmuxConfigCacheStore(rootURL: root)
        let first = UUID()
        let second = UUID()
        await store.save(entry, serverID: first)
        let loadedSecond = await store.load(serverID: second)
        XCTAssertNil(loadedSecond)
        await store.delete(serverID: second)
        let loadedFirst = await store.load(serverID: first)
        XCTAssertEqual(loadedFirst, entry)
    }

    func testACorruptFileGivesNilInsteadOfThrowing() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let serverID = UUID()
        let directory = root.appendingPathComponent("tmux-config", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("\(serverID.uuidString).json"))

        let store = FileBackedTmuxConfigCacheStore(rootURL: root)
        let loaded = await store.load(serverID: serverID)
        XCTAssertNil(loaded)
    }

    func testFailuresAreLoggedButAMissingFileIsNot() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = TestLogSink()
        let store = FileBackedTmuxConfigCacheStore(rootURL: root, logger: log.logger)
        let serverID = UUID()

        _ = await store.load(serverID: serverID)
        await store.delete(serverID: serverID)
        XCTAssertEqual(log.lines, [], "no file is not a failure")

        let directory = root.appendingPathComponent("tmux-config", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("\(serverID.uuidString).json"))
        _ = await store.load(serverID: serverID)
        XCTAssertTrue(log.contains("warning", "settings", "tmuxConfig.cacheLoadFailed"), "\(log.lines)")
        XCTAssertTrue(log.lines("tmuxConfig.cacheLoadFailed")[0].contains(" server_id=\(serverID.uuidString) "))

        // A file where the folder should be: neither a save nor a delete can work.
        try FileManager.default.removeItem(at: directory)
        try Data("x".utf8).write(to: directory)
        await store.save(entry, serverID: serverID)
        XCTAssertTrue(log.contains("warning", "settings", "tmuxConfig.cacheSaveFailed"), "\(log.lines)")
        XCTAssertFalse(log.lines.contains { $0.contains("@voicemux-theme") || $0.contains("dark") },
                       "option values stay out of the log")
    }

    func testAFailedDeleteIsLogged() async throws {
        let root = temporaryRoot()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path + "/tmux-config")
            try? FileManager.default.removeItem(at: root)
        }
        let log = TestLogSink()
        let store = FileBackedTmuxConfigCacheStore(rootURL: root, logger: log.logger)
        let serverID = UUID()
        await store.save(entry, serverID: serverID)
        let directory = root.appendingPathComponent("tmux-config", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)

        await store.delete(serverID: serverID)
        XCTAssertTrue(log.contains("warning", "settings", "tmuxConfig.cacheDeleteFailed"), "\(log.lines)")
    }

    func testInMemoryStoreSavesLoadsAndDeletes() async {
        let store = InMemoryTmuxConfigCacheStore()
        let serverID = UUID()
        await store.save(entry, serverID: serverID)
        let loaded = await store.load(serverID: serverID)
        XCTAssertEqual(loaded, entry)
        await store.delete(serverID: serverID)
        let afterDelete = await store.load(serverID: serverID)
        XCTAssertNil(afterDelete)
    }
}
