import Foundation
import XCTest

@testable import VoiceMux

/// The phone's own copy of the kitty uploads: kept per server, session and pane, given back as the `%output` payloads
/// tmux would have written, bounded, and dropped with the pane or the server.
final class KittyImageDiskCacheTests: XCTestCase {
    private var directory: URL!
    private let scope = KittyImageCacheScope(
        serverID: UUID(), host: "build.example",
        server: TmuxServerIdentity(serverPID: 4242, sessionID: 1, sessionCreated: 1_765_000_000)
    )

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KittyImageDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func passthrough(_ id: Int, bytes: Int = 8, keys: String? = nil) -> Data {
        Data("\u{1b}Ptmux;\u{1b}\u{1b}_G\(keys ?? "a=T,U=1,i=\(id)");".utf8)
            + Data(repeating: UInt8(ascii: "A"), count: bytes) + Data("\u{1b}\u{1b}\\\u{1b}\\".utf8)
    }

    func testAnUploadComesBackAsTmuxsPayloadsOneChunkEach() throws {
        let cache = KittyImageDiskCache(directory: directory)
        let chunks = [passthrough(7, keys: "a=T,U=1,i=7,m=1"), passthrough(7, bytes: 3, keys: "m=0")]
        cache.store(chunks, imageID: 7, pane: 3, scope: scope)

        let saved = try XCTUnwrap(cache.savedUpload(imageID: 7, pane: 3, scope: scope))
        XCTAssertEqual(saved.imageID, 7)
        XCTAssertEqual(saved.payloads, chunks.map(TmuxKittyUploadScanner.controlEscaped))
        XCTAssertTrue(saved.payloads.allSatisfy { !$0.contains(0x1B) && !$0.contains(UInt8(ascii: "\n")) })
        // Fed as tmux would have, it is the same upload to the scanner.
        var scanner = TmuxKittyUploadScanner()
        let lines = saved.payloads.map { Data("%output %3 ".utf8) + $0 + Data("\n".utf8) }.reduce(Data(), +)
        XCTAssertEqual(scanner.scan(lines), [.upload(3, imageID: 7, passthroughs: chunks)])

        XCTAssertEqual(cache.savedUploads(pane: 3, scope: scope).map(\.imageID), [7])
        XCTAssertNil(cache.savedUpload(imageID: 8, pane: 3, scope: scope))
        XCTAssertNil(cache.savedUpload(imageID: 7, pane: 4, scope: scope))
    }

    func testScopesDontShareUploads() {
        let cache = KittyImageDiskCache(directory: directory)
        cache.store([passthrough(1)], imageID: 1, pane: 0, scope: scope)
        func other(pid: UInt64 = 4242, session: UInt64 = 1, created: UInt64 = 1_765_000_000) -> KittyImageCacheScope {
            KittyImageCacheScope(
                serverID: self.scope.serverID, host: self.scope.host,
                server: TmuxServerIdentity(serverPID: pid, sessionID: session, sessionCreated: created)
            )
        }
        XCTAssertNil(cache.savedUpload(imageID: 1, pane: 0, scope: other(pid: 5000)), "a restarted server")
        XCTAssertNil(cache.savedUpload(imageID: 1, pane: 0, scope: other(session: 2)), "another session")
        XCTAssertNil(cache.savedUpload(imageID: 1, pane: 0, scope: other(created: 1_765_000_999)),
                     "a session with the same id from a restarted server with the same pid")
        XCTAssertNotNil(cache.savedUpload(imageID: 1, pane: 0, scope: scope))
    }

    func testNoHostOrSessionIsWrittenToDisk() throws {
        let cache = KittyImageDiskCache(directory: directory)
        cache.store([passthrough(1)], imageID: 1, pane: 0, scope: scope)
        _ = cache.totalBytes
        let paths = FileManager.default.enumerator(atPath: directory.path)?.allObjects as? [String] ?? []
        XCTAssertFalse(paths.isEmpty)
        XCTAssertFalse(paths.contains { $0.contains("build.example") || $0.contains("4242") }, "\(paths)")
        let values = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testTheLeastRecentlyUsedGoFirstPastTheCapacity() {
        let file = 4 + 4 + passthrough(0, bytes: 100).count
        let cache = KittyImageDiskCache(directory: directory, capacity: file * 3)
        for id in 1...3 { cache.store([passthrough(id, bytes: 100)], imageID: UInt32(id), pane: 0, scope: scope) }
        // Read 1, so 2 is the least recently used.
        Thread.sleep(forTimeInterval: 0.01)
        XCTAssertNotNil(cache.savedUpload(imageID: 1, pane: 0, scope: scope))
        cache.store([passthrough(4, bytes: 100)], imageID: 4, pane: 0, scope: scope)
        XCTAssertEqual(cache.savedUploads(pane: 0, scope: scope).map(\.imageID), [1, 3, 4])
        XCTAssertLessThanOrEqual(cache.totalBytes, file * 3)

        // One larger than all of it isn't kept, and drops nothing.
        cache.store([passthrough(5, bytes: file * 4)], imageID: 5, pane: 0, scope: scope)
        XCTAssertEqual(cache.savedUploads(pane: 0, scope: scope).map(\.imageID), [1, 3, 4])
    }

    func testAReplacedUploadIsTheNewOne() throws {
        let cache = KittyImageDiskCache(directory: directory)
        cache.store([passthrough(1, bytes: 4)], imageID: 1, pane: 0, scope: scope)
        cache.store([passthrough(1, bytes: 9)], imageID: 1, pane: 0, scope: scope)
        let saved = try XCTUnwrap(cache.savedUpload(imageID: 1, pane: 0, scope: scope))
        XCTAssertEqual(saved.payloads, [TmuxKittyUploadScanner.controlEscaped(passthrough(1, bytes: 9))])
    }

    func testDropsForgetTheImageThePaneAndTheServer() {
        let cache = KittyImageDiskCache(directory: directory)
        let otherServer = KittyImageCacheScope(
            serverID: UUID(), host: "h", server: TmuxServerIdentity(serverPID: 1, sessionID: 0, sessionCreated: 1)
        )
        for id in 1...2 { cache.store([passthrough(id)], imageID: UInt32(id), pane: 0, scope: scope) }
        cache.store([passthrough(3)], imageID: 3, pane: 1, scope: scope)
        cache.store([passthrough(4)], imageID: 4, pane: 0, scope: otherServer)

        cache.drop(imageID: 1, pane: 0, scope: scope)
        XCTAssertEqual(cache.savedUploads(pane: 0, scope: scope).map(\.imageID), [2])
        cache.dropPane(0, scope: scope)
        XCTAssertEqual(cache.savedUploads(pane: 0, scope: scope), [])
        XCTAssertEqual(cache.savedUploads(pane: 1, scope: scope).map(\.imageID), [3])
        cache.dropServer(scope.serverID)
        XCTAssertEqual(cache.savedUploads(pane: 1, scope: scope), [])
        XCTAssertEqual(cache.savedUploads(pane: 0, scope: otherServer).map(\.imageID), [4])
        XCTAssertEqual(cache.totalBytes, 4 + 4 + passthrough(4).count)
        cache.dropAll()
        XCTAssertEqual(cache.totalBytes, 0)
    }

    func testANewCacheReadsWhatAnEarlierOneKept() {
        let first = KittyImageDiskCache(directory: directory)
        first.store([passthrough(1)], imageID: 1, pane: 0, scope: scope)
        _ = first.totalBytes
        let relaunched = KittyImageDiskCache(directory: directory)
        XCTAssertEqual(relaunched.savedUploads(pane: 0, scope: scope).map(\.imageID), [1])
        XCTAssertEqual(relaunched.totalBytes, 4 + 4 + passthrough(1).count)
    }

    func testAnUnreadableFileIsDropped() throws {
        let cache = KittyImageDiskCache(directory: directory)
        cache.store([passthrough(1)], imageID: 1, pane: 0, scope: scope)
        _ = cache.totalBytes
        let file = try XCTUnwrap(
            (FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL])?
                .first { $0.pathExtension == "kitty" }
        )
        try Data("VMK1\u{ff}\u{ff}".utf8).write(to: file)
        XCTAssertNil(cache.savedUpload(imageID: 1, pane: 0, scope: scope))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// A save that fails says so at error level with the error's domain and code only: its description names the
    /// cache's files and folders.
    func testAFailedSaveIsLoggedWithoutItsPath() throws {
        let logs = directory.appendingPathComponent("logs", isDirectory: true)
        let store = VoiceMuxLogStore(directory: logs)
        let logger = VoiceMuxLogger(store: store, subsystem: "voicemux.tests")
        // Where the cache's folder should be, a file: nothing can be written under it.
        let blocked = directory.appendingPathComponent("blocked-cache-folder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocked)
        let cache = KittyImageDiskCache(directory: blocked, logger: logger)
        cache.store([passthrough(1)], imageID: 1, pane: 0, scope: scope)
        _ = cache.totalBytes
        store.flush()
        let text = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains("kittyImages.saveFailed") }, text)
        XCTAssertTrue(line.contains(" error terminal kittyImages.saveFailed "), String(line))
        XCTAssertTrue(line.contains("error_domain=NSCocoaErrorDomain") || line.contains("error_domain=NSPOSIXErrorDomain"),
                      String(line))
        XCTAssertTrue(line.contains("error_code="), String(line))
        XCTAssertFalse(line.contains("blocked-cache-folder") || line.contains("KittyImageDiskCacheTests-")
                       || line.contains("description"), String(line))
    }
}
