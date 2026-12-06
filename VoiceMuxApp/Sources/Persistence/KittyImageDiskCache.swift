import CryptoKit
import Foundation

/// Which tmux server and session a kept kitty upload came from: a pane id and an image id mean something only
/// within one tmux server's life and one session (`TmuxServerIdentity`: its pid, the session's id and when the
/// session was made, which tells two sessions apart that got the same id from a restarted server with a reused pid).
struct KittyImageCacheScope: Hashable, Sendable {
    /// The saved server the upload came through, so deleting the server drops its pictures.
    let serverID: UUID
    let host: String
    let tmuxServerPID: UInt64
    let sessionID: UInt64
    let sessionCreated: UInt64

    init(serverID: UUID, host: String, server: TmuxServerIdentity) {
        self.serverID = serverID
        self.host = host
        tmuxServerPID = server.serverPID
        sessionID = server.sessionID
        sessionCreated = server.sessionCreated
    }

    /// The scope's directory under its server's: a digest, so no host or session name is written to disk.
    var directoryName: String {
        let text = "\(host)\u{0}\(tmuxServerPID)\u{0}\(sessionID)\u{0}\(sessionCreated)"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// A kept kitty upload, ready to be fed again.
struct KittySavedUpload: Equatable, Sendable {
    let imageID: UInt32
    /// The upload as tmux writes it in a `%output` line after `%output %<pane> `: one payload per passthrough
    /// (one kitty chunk each), octal-escaped as tmux escapes it, without the line end. Each is fed as its own line.
    let payloads: [Data]
    /// The payloads' bytes in all.
    var bytes: Int { payloads.reduce(0) { $0 + $1.count } }
}

/// The phone's own copy of the kitty pictures programs in tmux sent (`TmuxKittyUploadScanner`), so a relaunched app,
/// or a reconnect whose old client had none to carry, can put them back: tmux keeps no passthrough.
///
/// - Kept under Caches (excluded from backup, the system may purge it), readable after the phone's first unlock
///   (`completeUntilFirstUserAuthentication`), as `<server>/<scope digest>/<pane>/<image>.kitty`.
/// - At most `capacity` bytes; past it the least recently used uploads go first. An upload larger than all of it
///   isn't kept.
/// - A pane's uploads go when it closes (`dropPane`), a server's when it is deleted (`dropServer`).
/// - Logs counts and sizes only, never a picture's bytes, a host or a session.
///
/// Writes go on its own queue, so the controller's queue never waits for the disk; reads wait for the writes before
/// them. Safe to use from any thread.
final class KittyImageDiskCache: @unchecked Sendable {
    static let shared = KittyImageDiskCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KittyImages", isDirectory: true)
    )

    static let defaultCapacity = 64 << 20
    private static let fileExtension = "kitty"
    /// A file's first bytes: the format's name and version.
    private static let magic = Array("VMK1".utf8)

    let directory: URL
    let capacity: Int
    private let queue = DispatchQueue(label: "io.github.brock8503.voicemux.kitty-image-cache", qos: .utility)
    private let logger: VoiceMuxLogger
    /// Each kept file's size and last use, by its path with symbolic links resolved; read from the disk on first use.
    private var index: [String: (bytes: Int, usedAt: Date)]?

    init(directory: URL, capacity: Int = KittyImageDiskCache.defaultCapacity, logger: VoiceMuxLogger = .shared) {
        self.directory = directory
        self.capacity = capacity
        self.logger = logger
    }

    // MARK: Writing

    /// Keeps `passthroughs` (an upload's, as `TmuxKittyUploadScanner` read them) for `imageID` in `pane`, replacing
    /// any upload kept for it.
    func store(_ passthroughs: [Data], imageID: UInt32, pane: TmuxPaneID, scope: KittyImageCacheScope) {
        queue.async { [self] in
            var file = Data(Self.magic)
            for passthrough in passthroughs {
                var length = UInt32(passthrough.count).littleEndian
                withUnsafeBytes(of: &length) { file.append(contentsOf: $0) }
                file.append(passthrough)
            }
            guard file.count <= capacity else {
                logger.log(.debug, .terminal, "kittyImages.tooLargeToKeep", ["bytes": file.count])
                return
            }
            let url = fileURL(imageID: imageID, pane: pane, scope: scope)
            do {
                try prepareDirectory(url.deletingLastPathComponent())
                try file.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                var index = loadedIndex()
                index[Self.key(url)] = (file.count, Date())
                self.index = index
                evict(keeping: Self.key(url))
                logger.log(.debug, .terminal, "kittyImages.saved", ["bytes": file.count, "chunks": passthroughs.count])
            } catch {
                let ns = error as NSError
                logger.log(.error, .terminal, "kittyImages.saveFailed", [
                    "bytes": file.count, "error_domain": ns.domain, "error_code": ns.code,
                ])
            }
        }
    }

    /// Forgets the upload kept for `imageID` in `pane`, as when the program deletes it.
    func drop(imageID: UInt32, pane: TmuxPaneID, scope: KittyImageCacheScope) {
        queue.async { [self] in remove(fileURL(imageID: imageID, pane: pane, scope: scope)) }
    }

    /// Forgets every upload kept for `pane`, as when it closes or its program deletes all its pictures.
    func dropPane(_ pane: TmuxPaneID, scope: KittyImageCacheScope) {
        queue.async { [self] in remove(paneDirectory(pane, scope: scope)) }
    }

    /// Forgets every upload kept for the saved server `serverID`, as when it is deleted.
    func dropServer(_ serverID: UUID) {
        queue.async { [self] in remove(directory.appendingPathComponent(serverID.uuidString, isDirectory: true)) }
    }

    /// Forgets everything.
    func dropAll() {
        queue.async { [self] in remove(directory) }
    }

    // MARK: Reading

    /// The upload kept for `imageID` in `pane`, as `%output` payloads; nil when none is kept or it can't be read.
    func savedUpload(imageID: UInt32, pane: TmuxPaneID, scope: KittyImageCacheScope) -> KittySavedUpload? {
        queue.sync { read(fileURL(imageID: imageID, pane: pane, scope: scope), imageID: imageID) }
    }

    /// Every upload kept for `pane`, by image id.
    func savedUploads(pane: TmuxPaneID, scope: KittyImageCacheScope) -> [KittySavedUpload] {
        queue.sync {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: paneDirectory(pane, scope: scope), includingPropertiesForKeys: nil
            )) ?? []
            return files.compactMap { url -> KittySavedUpload? in
                guard url.pathExtension == Self.fileExtension,
                      let imageID = UInt32(url.deletingPathExtension().lastPathComponent)
                else { return nil }
                return read(url, imageID: imageID)
            }.sorted { $0.imageID < $1.imageID }
        }
    }

    /// The kept files' bytes in all, once the writes before this are done.
    var totalBytes: Int {
        queue.sync { loadedIndex().values.reduce(0) { $0 + $1.bytes } }
    }

    // MARK: Private, on the queue

    private func read(_ url: URL, imageID: UInt32) -> KittySavedUpload? {
        guard let file = try? Data(contentsOf: url) else { return nil }
        guard let passthroughs = Self.passthroughs(in: file) else {
            logger.log(.warning, .terminal, "kittyImages.unreadable", ["bytes": file.count])
            remove(url)
            return nil
        }
        var index = loadedIndex()
        index[Self.key(url)] = (file.count, Date())
        self.index = index
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return KittySavedUpload(imageID: imageID, payloads: passthroughs.map(TmuxKittyUploadScanner.controlEscaped))
    }

    private static func passthroughs(in file: Data) -> [Data]? {
        guard file.starts(with: magic) else { return nil }
        var passthroughs: [Data] = []
        var offset = file.startIndex + magic.count
        while offset < file.endIndex {
            guard file.endIndex - offset >= 4 else { return nil }
            let length = file[offset..<(offset + 4)].enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset * 8) }
            offset += 4
            guard file.endIndex - offset >= length else { return nil }
            passthroughs.append(Data(file[offset..<(offset + length)]))
            offset += length
        }
        return passthroughs
    }

    private func evict(keeping kept: String) {
        var index = loadedIndex()
        var total = index.values.reduce(0) { $0 + $1.bytes }
        guard total > capacity else { return }
        var evicted = 0
        var evictedBytes = 0
        for (path, entry) in index.sorted(by: { $0.value.usedAt < $1.value.usedAt }) where path != kept {
            guard total > capacity else { break }
            try? FileManager.default.removeItem(atPath: path)
            index[path] = nil
            total -= entry.bytes
            evicted += 1
            evictedBytes += entry.bytes
        }
        self.index = index
        logger.log(.debug, .terminal, "kittyImages.evicted", ["images": evicted, "bytes": evictedBytes])
    }

    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Nothing kept there: already as wanted.
        } catch {
            let ns = error as NSError
            logger.log(.error, .terminal, "kittyImages.dropFailed", ["error_domain": ns.domain, "error_code": ns.code])
        }
        guard var index else { return }
        let removed = Self.key(url)
        index = index.filter { $0.key != removed && !$0.key.hasPrefix(removed + "/") }
        self.index = index
    }

    private func loadedIndex() -> [String: (bytes: Int, usedAt: Date)] {
        if let index { return index }
        var loaded: [String: (bytes: Int, usedAt: Date)] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == Self.fileExtension,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true
            else { continue }
            loaded[Self.key(url)] = (values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        index = loaded
        return loaded
    }

    private func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var root = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    /// A file's place in the index: its path with symbolic links resolved, however it was reached.
    private static func key(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    private func paneDirectory(_ pane: TmuxPaneID, scope: KittyImageCacheScope) -> URL {
        directory
            .appendingPathComponent(scope.serverID.uuidString, isDirectory: true)
            .appendingPathComponent(scope.directoryName, isDirectory: true)
            .appendingPathComponent(String(pane.rawValue), isDirectory: true)
    }

    private func fileURL(imageID: UInt32, pane: TmuxPaneID, scope: KittyImageCacheScope) -> URL {
        paneDirectory(pane, scope: scope)
            .appendingPathComponent("\(imageID).\(Self.fileExtension)").standardizedFileURL
    }
}
