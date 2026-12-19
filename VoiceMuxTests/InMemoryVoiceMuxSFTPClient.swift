import Foundation
@testable import VoiceMux

/// A server's files in memory, for code that writes through `VoiceMuxSFTPUploadClient`. Paths are kept as given;
/// a directory exists once it is made, and a file needs its directory.
actor InMemoryVoiceMuxSFTPClient: VoiceMuxSFTPUploadClient {
    enum Failure: Error, Equatable {
        case noSuchFile
        case injected
    }

    private(set) var files: [String: Data] = [:]
    private(set) var directories: Set<String>
    /// Every rename, in order.
    private(set) var renames: [(from: String, to: String)] = []
    /// The next appends fail with `Failure.injected` while this is above zero.
    private var appendFailuresLeft = 0

    init(directories: Set<String> = []) {
        self.directories = directories
    }

    func failNextAppends(_ count: Int) {
        appendFailuresLeft = count
    }

    func text(atPath path: String) -> String? {
        files[path].flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func appendData(_ data: Data, toFileAtPath path: String) async throws -> Int64 {
        if appendFailuresLeft > 0 {
            appendFailuresLeft -= 1
            throw Failure.injected
        }
        try requireParent(of: path)
        files[path, default: Data()].append(data)
        return Int64(files[path]?.count ?? 0)
    }

    func fileSize(atPath path: String) async throws -> Int64? {
        files[path].map { Int64($0.count) }
    }

    func makeDirectory(atPath path: String) async throws -> VoiceMuxSFTPMakeDirectoryResult {
        if directories.contains(path) || files[path] != nil {
            return .refused
        }
        let parent = (path as NSString).deletingLastPathComponent
        if !parent.isEmpty, !directories.contains(parent) {
            return .parentMissing
        }
        directories.insert(path)
        return .created
    }

    func itemExists(atPath path: String) async throws -> Bool {
        directories.contains(path) || files[path] != nil
    }

    func realPath(atPath path: String) async throws -> String {
        path.hasPrefix("/") ? path : "/home/voicemux/\(path)"
    }

    func uploadFile(
        from localURL: URL,
        to remotePath: String,
        progress: @escaping VoiceMuxSFTPFileUploadProgressHandler
    ) async throws {
        try requireParent(of: remotePath)
        let data = try Data(contentsOf: localURL)
        files[remotePath] = data
        await progress(Int64(data.count))
    }

    func renameFile(from temporaryPath: String, to finalPath: String) async throws {
        guard let data = files.removeValue(forKey: temporaryPath) else {
            throw Failure.noSuchFile
        }
        renames.append((temporaryPath, finalPath))
        files[finalPath] = data
    }

    func removeFileIfExists(atPath path: String) async throws {
        files.removeValue(forKey: path)
    }

    private func requireParent(of path: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard parent.isEmpty || directories.contains(parent) else {
            throw Failure.noSuchFile
        }
    }
}
