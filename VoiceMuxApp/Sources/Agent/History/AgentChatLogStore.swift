import Foundation
import os

/// Keeps the chat history in Application Support: `index.json`, an `AgentChatLogEntry` per conversation for the
/// list, and each conversation in `conversations/<id>.json`, read only when opened. Excluded from backup and
/// protected until the phone is first unlocked, as `AgentHistoryStore` is. Nothing of it is ever logged: events
/// carry counts, and a failure only its error domain and code, since an error's description names the file.
final class AgentChatLogStore: Sendable {
    static let shared = AgentChatLogStore()

    static let defaultDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support.appendingPathComponent("AgentChatLog", isDirectory: true)
    }()

    let directory: URL
    private let now: @Sendable () -> Date
    private let retention: @Sendable () -> AgentChatLogRetention
    /// One reader or writer at a time, so an append and a trim never interleave their index writes.
    private let lock = OSAllocatedUnfairLock()

    init(
        directory: URL = AgentChatLogStore.defaultDirectory,
        now: @escaping @Sendable () -> Date = { Date() },
        retention: @escaping @Sendable () -> AgentChatLogRetention = { AgentChatLogSettings.retention() }
    ) {
        self.directory = directory
        self.now = now
        self.retention = retention
    }

    var indexURL: URL { directory.appendingPathComponent("index.json") }
    var conversationsURL: URL { directory.appendingPathComponent("conversations", isDirectory: true) }

    func conversationURL(_ id: UUID) -> URL {
        conversationsURL.appendingPathComponent("\(id.uuidString).json")
    }

    /// The saved conversations, oldest first, trimmed of those past Keep.
    func entries() -> [AgentChatLogEntry] {
        lock.withLock { trimmedLocked() }
    }

    /// A saved conversation's turns; nil when it is gone or can't be read.
    func conversation(_ id: UUID) -> AgentChatLogConversation? {
        lock.withLock {
            guard let data = try? Data(contentsOf: conversationURL(id)) else { return nil }
            return try? Self.decoder.decode(AgentChatLogConversation.self, from: data)
        }
    }

    /// Saves a conversation that ended, then trims.
    func append(_ conversation: AgentChatLogConversation) {
        lock.withLock {
            // An index that's there but can't be read would be overwritten with this one conversation.
            guard case .known(var index, _) = readIndexLocked() else { return }
            do {
                try prepareDirectory()
                try write(Self.encoder.encode(conversation), to: conversationURL(conversation.id))
                index.removeAll { $0.id == conversation.id }
                index.append(AgentChatLogEntry(conversation))
                try writeIndex(index)
                VoiceMuxLog.info(.agent, "chatLog.saved", ["turns": conversation.turns.turns.count])
            } catch {
                logFailure("chatLog.saveFailed", error)
            }
            _ = trimmedLocked()
        }
    }

    /// Removes what is past Keep now, as when Keep is shortened.
    func trim() {
        lock.withLock { _ = trimmedLocked() }
    }

    /// Deletes every saved conversation.
    func clear() {
        lock.withLock {
            do {
                try FileManager.default.removeItem(at: directory)
                VoiceMuxLog.info(.agent, "chatLog.cleared")
            } catch {
                let nsError = error as NSError
                guard !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError) else { return }
                logFailure("chatLog.clearFailed", error)
            }
        }
    }

    // MARK: Locked

    /// What reading the index found.
    private enum IndexRead {
        /// The index, and whether it came from `index.json` as written, so that it names every file the store keeps.
        case known([AgentChatLogEntry], complete: Bool)
        /// `index.json` is there but can't be read, as before the first unlock: what the files show, to list only.
        case unreadable([AgentChatLogEntry])
    }

    /// The index without entries past Keep; their files go first and the index after, so a crash between leaves an
    /// orphan file (removed next time) rather than an entry without one. Orphans go only when `index.json` was read
    /// as written; when it couldn't be read nothing is removed or written.
    private func trimmedLocked() -> [AgentChatLogEntry] {
        let cutoff = retention().cutoff(now: now())
        func keep(_ entries: [AgentChatLogEntry]) -> [AgentChatLogEntry] {
            cutoff.map { cutoff in entries.filter { $0.endedAt >= cutoff } } ?? entries
        }
        let index: [AgentChatLogEntry], complete: Bool
        switch readIndexLocked() {
        case .unreadable(let rebuilt): return keep(rebuilt)
        case .known(let entries, let wasComplete): (index, complete) = (entries, wasComplete)
        }
        let kept = keep(index)
        let keptIDs = Set(kept.map(\.id))
        let trimmedIDs = Set(index.map(\.id)).subtracting(keptIDs)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: conversationsURL, includingPropertiesForKeys: nil
        )) ?? []
        let stale = files.filter { file in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { return complete }
            return trimmedIDs.contains(id) || (complete && !keptIDs.contains(id))
        }
        for file in stale { try? FileManager.default.removeItem(at: file) }
        if kept.count != index.count {
            do {
                try writeIndex(kept)
                VoiceMuxLog.info(.agent, "chatLog.trimmed", ["conversations": index.count - kept.count])
            } catch {
                logFailure("chatLog.saveFailed", error)
            }
        }
        return kept
    }

    /// The index as written; rebuilt from the conversation files when it's missing or damaged.
    private func readIndexLocked() -> IndexRead {
        guard let data = try? Data(contentsOf: indexURL) else {
            let rebuilt = rebuiltIndexLocked()
            guard FileManager.default.fileExists(atPath: indexURL.path) else { return .known(rebuilt, complete: false) }
            VoiceMuxLog.error(.agent, "chatLog.indexUnreadable")
            return .unreadable(rebuilt)
        }
        if let index = try? Self.decoder.decode([AgentChatLogEntry].self, from: data) {
            return .known(index, complete: true)
        }
        VoiceMuxLog.error(.agent, "chatLog.unreadable")
        let rebuilt = rebuiltIndexLocked()
        try? writeIndex(rebuilt)
        return .known(rebuilt, complete: false)
    }

    private func rebuiltIndexLocked() -> [AgentChatLogEntry] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: conversationsURL, includingPropertiesForKeys: nil
        )) ?? []
        return files
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? Self.decoder.decode(AgentChatLogConversation.self, from: $0) }
            .map(AgentChatLogEntry.init)
            .sorted { $0.endedAt < $1.endedAt }
    }

    private func writeIndex(_ index: [AgentChatLogEntry]) throws {
        try prepareDirectory()
        try write(Self.encoder.encode(index), to: indexURL)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: conversationsURL, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = directory
        try root.setResourceValues(values)
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func logFailure(_ event: StaticString, _ error: Error) {
        let nsError = error as NSError
        VoiceMuxLog.error(.agent, event, ["error_domain": nsError.domain, "error_code": nsError.code])
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
