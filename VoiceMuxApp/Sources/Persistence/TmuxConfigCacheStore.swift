import Foundation

/// The raw `@voicemux-*` options read from one server, kept so a newer parser re-parses them on load.
struct TmuxConfigCacheEntry: Codable, Equatable, Sendable {
    let options: [String: String]
    let readAt: Date
}

/// Remembers each server's last-read tmux options, so its settings apply before the next read finishes.
protocol TmuxConfigCacheStore: Sendable {
    /// The server's cached entry; nil when there is none or it can't be read.
    func load(serverID: UUID) async -> TmuxConfigCacheEntry?
    func save(_ entry: TmuxConfigCacheEntry, serverID: UUID) async
    func delete(serverID: UUID) async
}

/// Keeps each server's entry in `tmux-config/<uuid>.json` under the VoiceMux storage root. A cache is only an
/// optimization, so a failure is logged and otherwise treated as no entry; a missing file is no failure.
actor FileBackedTmuxConfigCacheStore: TmuxConfigCacheStore {
    private let directory: URL
    private let logger: VoiceMuxLogger

    init(rootURL: URL, logger: VoiceMuxLogger = .shared) {
        directory = rootURL.appendingPathComponent("tmux-config", isDirectory: true)
        self.logger = logger
    }

    func load(serverID: UUID) async -> TmuxConfigCacheEntry? {
        do {
            return try await store(for: serverID).load().first
        } catch {
            logger.log(.warning, .settings, "tmuxConfig.cacheLoadFailed",
                       ["server_id": serverID.uuidString], error: error)
            return nil
        }
    }

    func save(_ entry: TmuxConfigCacheEntry, serverID: UUID) async {
        do {
            try await store(for: serverID).save([entry])
        } catch {
            logger.log(.warning, .settings, "tmuxConfig.cacheSaveFailed",
                       ["server_id": serverID.uuidString], error: error)
        }
    }

    func delete(serverID: UUID) async {
        do {
            try FileManager.default.removeItem(at: fileURL(for: serverID))
        } catch CocoaError.fileNoSuchFile {
            // Nothing cached: already as wanted.
        } catch {
            logger.log(.warning, .settings, "tmuxConfig.cacheDeleteFailed",
                       ["server_id": serverID.uuidString], error: error)
        }
    }

    private func fileURL(for serverID: UUID) -> URL {
        directory.appendingPathComponent("\(serverID.uuidString).json")
    }

    private func store(for serverID: UUID) -> JSONFileStore<TmuxConfigCacheEntry> {
        JSONFileStore(fileURL: fileURL(for: serverID))
    }
}

actor InMemoryTmuxConfigCacheStore: TmuxConfigCacheStore {
    private var entries: [UUID: TmuxConfigCacheEntry] = [:]

    init() {}

    func load(serverID: UUID) async -> TmuxConfigCacheEntry? { entries[serverID] }

    func save(_ entry: TmuxConfigCacheEntry, serverID: UUID) async { entries[serverID] = entry }

    func delete(serverID: UUID) async { entries[serverID] = nil }
}
