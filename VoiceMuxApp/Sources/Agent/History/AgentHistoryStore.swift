import Foundation
import os

/// Keeps `AgentHistory` in one JSON file in Application Support, excluded from backup and protected until the
/// phone is first unlocked. Nothing of it is ever logged: a failure logs only its error domain and code, since an
/// error's description names the file.
final class AgentHistoryStore: Sendable {
    static let shared = AgentHistoryStore()

    static let defaultDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support.appendingPathComponent("AgentHistory", isDirectory: true)
    }()

    let directory: URL
    private let now: @Sendable () -> Date
    private let clears = OSAllocatedUnfairLock(initialState: 0)

    init(directory: URL = AgentHistoryStore.defaultDirectory, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    var fileURL: URL { directory.appendingPathComponent("history.json") }

    /// The history as kept, pruned of what is past its retention; what was pruned is gone from the file too.
    func load() -> AgentHistory {
        guard let data = try? Data(contentsOf: fileURL) else { return AgentHistory() }
        guard let stored = try? Self.decoder.decode(AgentHistory.self, from: data) else {
            VoiceMuxLog.error(.agent, "history.unreadable")
            return AgentHistory()
        }
        let pruned = stored.pruned(now: now())
        if pruned != stored { save(pruned) }
        return pruned
    }

    /// Adds a conversation that ended, after what is kept.
    func append(_ conversation: AgentHistoryConversation) {
        var history = load()
        history.conversations.append(conversation)
        save(history)
    }

    /// Replaces the history, as compaction does.
    func save(_ history: AgentHistory) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var root = directory
            try root.setResourceValues(values)
            try Self.encoder.encode(history).write(
                to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            let nsError = error as NSError
            VoiceMuxLog.error(
                .agent, "history.saveFailed", ["error_domain": nsError.domain, "error_code": nsError.code]
            )
        }
    }

    /// How many times `clear` ran; a compaction that began before one doesn't save.
    var clearCount: Int { clears.withLock { $0 } }

    /// Deletes every turn and the summary.
    func clear() {
        clears.withLock { $0 += 1 }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            let nsError = error as NSError
            guard !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError) else { return }
            VoiceMuxLog.error(
                .agent, "history.clearFailed", ["error_domain": nsError.domain, "error_code": nsError.code]
            )
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
