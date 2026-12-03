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

/// Keeps each server's entry in `tmux-config/<uuid>.json` under the VoiceMux storage root.
actor FileBackedTmuxConfigCacheStore: TmuxConfigCacheStore {
    private let directory: URL

    init(rootURL: URL) {
        directory = rootURL.appendingPathComponent("tmux-config", isDirectory: true)
    }

    func load(serverID: UUID) async -> TmuxConfigCacheEntry? {
        // A cache is only an optimization: an unreadable file is the same as no file.
        try? await store(for: serverID).load().first
    }

    func save(_ entry: TmuxConfigCacheEntry, serverID: UUID) async {
        try? await store(for: serverID).save([entry])
    }

    func delete(serverID: UUID) async {
        try? FileManager.default.removeItem(at: fileURL(for: serverID))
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
