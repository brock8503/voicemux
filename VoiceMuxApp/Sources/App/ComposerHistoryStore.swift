import Foundation
import UIKit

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
#if DEBUG
    /// Made once per launch; an in-process test's next launch (`TestReset`) makes it again from the file, after
    /// planting what that launch's environment asks for.
    static var shared: ComposerHistoryStore {
        if let launched { return launched }
        switch ProcessInfo.processInfo.environment["VOICEMUX_UI_TEST_COMPOSER_HISTORY"] {
        case "unreadable": plantUnreadableHistory(in: defaultDirectory)
        case "failed": plantFailedSend(in: defaultDirectory)
        default: break
        }
        let store = ComposerHistoryStore(directory: defaultDirectory)
        launched = store
        return store
    }

    private static var launched: ComposerHistoryStore?

    static func reloadForInProcessTests() { launched = nil }
#else
    static let shared = ComposerHistoryStore(directory: defaultDirectory)
#endif
    static let maxEntries = 500
    static let maxBytes = 2 * 1024 * 1024
    static let savingKey = "composerHistory.saving"
    /// Atomic, and unreadable while the device is locked.
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtection]

    @Published private(set) var entries: [ComposerHistoryEntry]
    /// The earlier history couldn't be read. It is kept, in its file or the aside copy, until a read gets it
    /// or `clearAll()` deletes it; new messages are kept meanwhile and go after it.
    @Published private(set) var earlierHistoryUnreadable = false
    /// The last save failed; the next good one clears it.
    @Published private(set) var lastSaveFailed = false

    private let fileURL: URL
    /// Where a history file that doesn't decode waits. One copy at most: a later bad file never replaces it.
    private let asideURL: URL
    /// The history file is there but couldn't be opened (the device locked, most often): it is left as it is,
    /// and saves wait until it is read, so they don't write over it.
    private var fileUnopened = false
    /// The history file was read, or found not to decode: after that the file on disk is only this launch's
    /// saves, so a retry never reads it again (it would bring back what a failed save left on disk, such as a
    /// history the user cleared).
    private var didReadFile = false
    private var protectedDataObserver: NSObjectProtocol?
    private let defaults: UserDefaults
    private let now: () -> Date

#if DEBUG
    /// UI tests: a history file that doesn't decode, and no aside copy from an earlier run.
    private static func plantUnreadableHistory(in directory: URL) {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("not json".utf8).write(to: directory.appendingPathComponent("history.json"))
    }

    /// UI tests: a history of one message whose send failed, to a terminal pane.
    private static func plantFailedSend(in directory: URL) {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entry = ComposerHistoryEntry(
            id: UUID(), text: "open my ui-test session", date: Date(),
            target: .terminal(label: nil, path: ["init", "voicemux", "claude"]), outcome: .failed
        )
        try? JSONEncoder().encode([entry]).write(to: directory.appendingPathComponent("history.json"))
    }
#endif

    /// Application Support/ComposerHistory.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ComposerHistory", isDirectory: true)
    }

    init(directory: URL, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        fileURL = directory.appendingPathComponent("history.json")
        asideURL = directory.appendingPathComponent("history.unread.json")
        self.defaults = defaults
        self.now = now
        entries = []
        readEarlierHistory(isRetry: false)
        // The file is unreadable while the device is locked, so a launch before the unlock reads it once it opens.
        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tryAgainIfNeeded() }
        }
    }

    /// Composer History's Try Again: reads the earlier history again, and saves again.
    func tryAgain() {
        readEarlierHistory(isRetry: true)
        save()
    }

    /// A quiet retry, for when Composer History opens or the device unlocks.
    func tryAgainIfNeeded() {
        guard earlierHistoryUnreadable || lastSaveFailed else { return }
        readEarlierHistory(isRetry: false)
        if lastSaveFailed { save() }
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

    /// Deletes the earlier history that couldn't be read too.
    func clearAll() {
        entries = []
        // What the file held is discarded too, so a retry after a failed save never reads it back.
        fileUnopened = false
        didReadFile = true
        remove(asideURL)
        earlierHistoryUnreadable = false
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
        guard !fileUnopened else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: Self.writeOptions)
            if lastSaveFailed { lastSaveFailed = false }
        } catch {
            // The error only: the history's text never goes to the log. Once per run of failures.
            if !lastSaveFailed {
                VoiceMuxLog.error(.app, "composerHistory.saveFailed", ["entries": entries.count], error: error)
            }
            lastSaveFailed = true
        }
    }

    /// Reads the history file, if it isn't read yet, then the aside copy, putting what they hold in front of
    /// this launch's entries, once each. A file that doesn't decode goes aside; one that doesn't open stays.
    private func readEarlierHistory(isRetry: Bool) {
        let wasUnreadable = earlierHistoryUnreadable
        if !didReadFile {
            do {
                let wasUnopened = fileUnopened
                prepend(try Self.read(fileURL))
                fileUnopened = false
                didReadFile = true
                if wasUnopened { save() }
            } catch is DecodingError {
                if !wasUnreadable || isRetry {
                    VoiceMuxLog.error(.app, "composerHistory.loadFailed", ["cause": "decode"])
                }
                fileUnopened = false
                didReadFile = true
                setAside()
            } catch {
                if !wasUnreadable || isRetry { VoiceMuxLog.error(.app, "composerHistory.loadFailed", error: error) }
                fileUnopened = true
            }
        }
        var asideUnread = false
        if FileManager.default.fileExists(atPath: asideURL.path) {
            do {
                let earlier = try Self.read(asideURL)
                prepend(earlier)
                save()
                if !lastSaveFailed, !fileUnopened {
                    remove(asideURL)
                    VoiceMuxLog.info(.app, "composerHistory.asideMerged", ["entries": earlier.count])
                } else {
                    asideUnread = FileManager.default.fileExists(atPath: asideURL.path)
                }
            } catch {
                if isRetry { VoiceMuxLog.error(.app, "composerHistory.asideReadFailed", error: error) }
                asideUnread = true
            }
        }
        earlierHistoryUnreadable = fileUnopened || asideUnread
    }

    /// Adds `earlier` in date order, skipping entries already here, within the caps. Ties keep `earlier` first.
    private func prepend(_ earlier: [ComposerHistoryEntry]) {
        guard !earlier.isEmpty else { return }
        let current = Set(entries.map(\.id))
        let merged = earlier.filter { !current.contains($0.id) } + entries
        entries = merged.enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
            .map(\.element)
        trim()
    }

    /// Moves a history file that doesn't decode aside, so the next save doesn't write over it. An aside copy
    /// already there is kept and the newer bad file dropped: the aside copy is the history from before the first
    /// failure, while the newer file holds only what was saved since, and one copy at most keeps a run of bad
    /// files from piling up.
    private func setAside() {
        let files = FileManager.default
        do {
            if files.fileExists(atPath: asideURL.path) {
                try files.removeItem(at: fileURL)
                VoiceMuxLog.warning(.app, "composerHistory.asideKept")
            } else {
                try files.moveItem(at: fileURL, to: asideURL)
                VoiceMuxLog.info(.app, "composerHistory.setAside")
            }
        } catch {
            VoiceMuxLog.error(.app, "composerHistory.setAsideFailed", error: error)
        }
    }

    private func remove(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            VoiceMuxLog.error(.app, "composerHistory.removeFailed", error: error)
        }
    }

    /// The file's entries, none if it isn't there. A send still pending when the app last stopped never
    /// finished in that launch, so it reads as failed.
    private static func read(_ url: URL) throws -> [ComposerHistoryEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([ComposerHistoryEntry].self, from: data).map { entry in
            var entry = entry
            if entry.outcome == .pending { entry.outcome = .failed }
            return entry
        }
    }
}
