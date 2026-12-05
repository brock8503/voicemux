import Foundation

/// Where a composer message went: the terminal's compose bar (named by its session and window when known) or
/// the agent's drawer.
enum ComposerHistoryTarget: Codable, Equatable, Sendable {
    /// `path` is the session, window and pane, as the terminal's title shows them; older entries have only the
    /// short label.
    case terminal(label: String?, path: [String]? = nil)
    case agent

    /// What the history row says: "init › voicemux › claude", or "Agent".
    var breadcrumb: String {
        switch self {
        case .agent: "Agent"
        case .terminal(let label, let path):
            path.flatMap { $0.isEmpty ? nil : $0.joined(separator: " › ") } ?? label ?? "Terminal"
        }
    }
}

/// What became of a composer message. It is kept as `pending` before the send is tried, so a send that never
/// returns still leaves it in the history.
enum ComposerHistoryOutcome: String, Codable, Equatable, Sendable {
    case pending
    case sent
    /// The send was tried and didn't complete: an upload, the connection or the agent failed.
    case failed
    /// The destination refused it: the terminal took no paste, or there was no agent to send it to.
    case rejected
}

struct ComposerHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let text: String
    let date: Date
    let target: ComposerHistoryTarget
    var outcome: ComposerHistoryOutcome
    /// Whether dictation wrote any of it; nil in entries from before this was kept.
    var dictated: Bool?

    var isDictated: Bool { dictated ?? false }
}

/// Records a composer message before its send and its outcome after; `ComposerHistoryStore` is the app's.
@MainActor protocol ComposerHistoryRecording: AnyObject {
    /// Keeps `text` as pending, unless saving is off or it is empty; the id to give its outcome with.
    func recordBeforeSend(_ text: String, target: ComposerHistoryTarget, dictated: Bool) -> UUID?
    func setOutcome(_ outcome: ComposerHistoryOutcome, for id: UUID?)
}

/// Every message sent from either composer, typed or dictated, newest last, so one whose send failed is never
/// lost. Kept on this device only, in a file with complete protection (unreadable while the device is locked),
/// capped at `maxEntries` and `maxBytes` of text by dropping the oldest. Its text is never logged, and it lives
/// outside the Logs folder, so Export Logs never takes it.
@MainActor final class ComposerHistoryStore: ObservableObject, ComposerHistoryRecording {
    static let shared = ComposerHistoryStore(directory: defaultDirectory)
    static let maxEntries = 500
    static let maxBytes = 2 * 1024 * 1024
    static let savingKey = "composerHistory.saving"
    /// Atomic, and unreadable while the device is locked.
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtection]

    @Published private(set) var entries: [ComposerHistoryEntry]

    private let fileURL: URL
    private let defaults: UserDefaults
    private let now: () -> Date

    /// Application Support/ComposerHistory.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ComposerHistory", isDirectory: true)
    }

    init(directory: URL, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        fileURL = directory.appendingPathComponent("history.json")
        self.defaults = defaults
        self.now = now
        // A send still pending when the app last stopped never finished in that launch.
        entries = Self.load(from: fileURL).map { entry in
            var entry = entry
            if entry.outcome == .pending { entry.outcome = .failed }
            return entry
        }
    }

    /// Whether new messages are kept; on unless turned off in Settings. Turning it off keeps what is there.
    var isSaving: Bool {
        get { defaults.object(forKey: Self.savingKey) as? Bool ?? true }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Self.savingKey)
        }
    }

    func recordBeforeSend(_ text: String, target: ComposerHistoryTarget, dictated: Bool = false) -> UUID? {
        guard isSaving, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let entry = ComposerHistoryEntry(
            id: UUID(), text: text, date: now(), target: target, outcome: .pending, dictated: dictated
        )
        entries.append(entry)
        trim()
        save()
        return entry.id
    }

    func setOutcome(_ outcome: ComposerHistoryOutcome, for id: UUID?) {
        guard let id, let index = entries.firstIndex(where: { $0.id == id }), entries[index].outcome != outcome else {
            return
        }
        entries[index].outcome = outcome
        save()
    }

    func delete(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    func clearAll() {
        entries = []
        save()
    }

    /// Drops the oldest entries past either cap; the newest is always kept, however long.
    private func trim() {
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        var bytes = entries.reduce(0) { $0 + $1.text.utf8.count }
        while bytes > Self.maxBytes, entries.count > 1 {
            bytes -= entries.removeFirst().text.utf8.count
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: Self.writeOptions)
        } catch {
            // The error only: the history's text never goes to the log.
            VoiceMuxLog.error(.app, "composerHistory.saveFailed", ["entries": entries.count], error: error)
        }
    }

    private static func load(from url: URL) -> [ComposerHistoryEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            return try JSONDecoder().decode([ComposerHistoryEntry].self, from: Data(contentsOf: url))
        } catch {
            VoiceMuxLog.error(.app, "composerHistory.loadFailed", error: error)
            return []
        }
    }
}
