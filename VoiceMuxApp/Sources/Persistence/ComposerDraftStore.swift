import Combine
import CryptoKit
import Foundation
import UIKit

/// Which pane a composer draft was written for: the saved server, the tmux session's name, which tmux server and
/// session that was (`TmuxServerIdentity`: the server's pid, the session's id and when it was made) and the pane.
/// tmux numbers panes from the start again after its server restarts, so a pane id alone could name a new pane in a
/// session of the same name; the server's pid and the session's creation time change then, and so does the key.
struct ComposerDraftKey: Equatable, Sendable {
    let serverID: UUID
    let sessionName: String
    let tmuxServer: TmuxServerIdentity
    let pane: TmuxPaneID

    /// The draft's file name, without its extension: the SHA-256 of the whole identity, so no name reaches the disk.
    var fileName: String {
        let fields = [
            serverID.uuidString, sessionName, "\(tmuxServer.serverPID)", "\(tmuxServer.sessionID)",
            "\(tmuxServer.sessionCreated)", "\(pane.rawValue)",
        ]
        return ComposerDraftStore.digest(fields.joined(separator: "\u{0}"))
    }
}

/// The composer's drafts, kept on this device across launches: one file per pane, as
/// `<SHA-256 of the server's UUID>/<ComposerDraftKey.fileName>.json` under Application Support/ComposerDrafts,
/// holding `{text, savedAt}` and nothing else (`Policy.keepsAttachments`).
///
/// - Written atomically, unreadable once the phone locks unless already open (`completeFileProtectionUnlessOpen`);
///   the folder is excluded from backup and lies outside the Logs folder, so Export Logs never takes it.
/// - A draft older than `Policy.expiry` is dropped when read and by `pruneExpired()`; a server's go with it
///   (`dropServer`).
/// - Logs `draftSaved` with a byte count, and `draftSaveFailed`, `draftLoadFailed` and `draftDeleteFailed` with the
///   error's domain and code only (its description names the file, whose name is the key); never the text, the key
///   or a name.
///
/// Synchronous; `ComposerDraftPersistence` calls it off the main thread. Safe to use from any thread.
struct ComposerDraftStore: Sendable {
    /// The user's choices for kept drafts, in one place.
    enum Policy {
        /// How long a draft is kept after it was last saved.
        static let expiry: TimeInterval = 7 * 24 * 3600
        /// Whether a draft's photos and files are kept with its text. They are not: only the text is.
        static let keepsAttachments = false
    }

    /// Atomic, and unreadable while the device is locked unless the file is already open.
    static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
    static let fileExtension = "json"

    /// Application Support/ComposerDrafts.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ComposerDrafts", isDirectory: true)
    }

    static let shared = ComposerDraftStore(directory: defaultDirectory)

    private struct Saved: Codable {
        let text: String
        let savedAt: Date
    }

    let directory: URL
    let logger: VoiceMuxLogger
    let now: @Sendable () -> Date
    /// Reads a draft's file; a test's can fail as a locked phone's read does.
    private let readFile: @Sendable (URL) throws -> Data

    init(
        directory: URL,
        logger: VoiceMuxLogger = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
        readFile: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) }
    ) {
        self.directory = directory
        self.logger = logger
        self.now = now
        self.readFile = readFile
    }

    /// Keeps `text` for `key`, replacing what was kept; empty text deletes it.
    func save(_ text: String, for key: ComposerDraftKey) {
        guard !text.isEmpty else { return delete(key) }
        let bytes = text.utf8.count
        do {
            let data = try JSONEncoder().encode(Saved(text: text, savedAt: now()))
            let url = fileURL(key)
            try prepareDirectory(url.deletingLastPathComponent())
            try data.write(to: url, options: Self.writeOptions)
            logger.log(.info, .app, "draftSaved", ["bytes": bytes])
        } catch {
            logger.log(.error, .app, "draftSaveFailed", pairs: [("bytes", "\(bytes)")] + Self.errorCodes(error))
        }
    }

    /// The text kept for `key`, unless there is none, it is older than `Policy.expiry` or it can't be read. An old
    /// file, or one that reads but isn't a draft, is deleted; one that can't be read is kept, since a locked phone
    /// can't read it (`completeFileProtectionUnlessOpen`) and it may be read later.
    func load(_ key: ComposerDraftKey) -> String? {
        if case .draft(let text) = loadResult(key) { return text }
        return nil
    }

    enum LoadResult: Equatable {
        case none
        case draft(String)
        /// There is a file, which can't be read now (the phone is locked).
        case unreadable
    }

    /// `load`, telling a draft that can't be read now from none.
    func loadResult(_ key: ComposerDraftKey) -> LoadResult {
        let url = fileURL(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        switch read(url) {
        case .unreadable:
            return .unreadable
        case .corrupt, .expired:
            remove(url)
            return .none
        case .draft(let saved):
            return saved.text.isEmpty ? .none : .draft(saved.text)
        }
    }

    func delete(_ key: ComposerDraftKey) {
        remove(fileURL(key))
    }

    /// Deletes every draft kept for the saved server `serverID`, as when it is removed.
    func dropServer(_ serverID: UUID) {
        remove(serverDirectory(serverID))
    }

    func dropAll() {
        remove(directory)
    }

    /// Deletes every draft older than `Policy.expiry` or not a draft, and any server folder left empty. A file that
    /// can't be read now (the phone is locked) is kept.
    func pruneExpired() {
        let manager = FileManager.default
        guard let servers = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for server in servers {
            let files = (try? manager.contentsOfDirectory(at: server, includingPropertiesForKeys: nil)) ?? []
            var kept = 0
            for file in files {
                switch read(file) {
                case .draft, .unreadable: kept += 1
                case .corrupt, .expired: remove(file)
                }
            }
            if kept == 0 { remove(server) }
        }
    }

    private enum ReadResult {
        case draft(Saved)
        case unreadable
        case corrupt
        case expired
    }

    /// Reads one draft file, logging `draftLoadFailed` when it can't be read or isn't a draft.
    private func read(_ url: URL) -> ReadResult {
        let data: Data
        do {
            data = try readFile(url)
        } catch {
            logger.log(.error, .app, "draftLoadFailed", pairs: [("reason", "read")] + Self.errorCodes(error))
            return .unreadable
        }
        let saved: Saved
        do {
            saved = try JSONDecoder().decode(Saved.self, from: data)
        } catch {
            logger.log(.error, .app, "draftLoadFailed", pairs: [("reason", "decode"), ("bytes", "\(data.count)")]
                + Self.errorCodes(error))
            return .corrupt
        }
        return isExpired(saved.savedAt) ? .expired : .draft(saved)
    }

    /// Removes a file or folder; one already gone is no failure.
    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        } catch {
            let ns = error as NSError
            if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOENT) { return }
            logger.log(.error, .app, "draftDeleteFailed", pairs: Self.errorCodes(error))
        }
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func isExpired(_ savedAt: Date) -> Bool {
        now().timeIntervalSince(savedAt) > Policy.expiry
    }

    private func serverDirectory(_ serverID: UUID) -> URL {
        directory.appendingPathComponent(Self.digest(serverID.uuidString), isDirectory: true)
    }

    private func fileURL(_ key: ComposerDraftKey) -> URL {
        serverDirectory(key.serverID).appendingPathComponent(key.fileName + "." + Self.fileExtension)
    }

    private func prepareDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var root = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    /// The error's domain and code, and its underlying error's: their descriptions name the draft's file.
    private static func errorCodes(_ error: any Error) -> [(String, String)] {
        let ns = error as NSError
        var pairs = [("error_domain", ns.domain), ("error_code", "\(ns.code)")]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            pairs += [("underlying_domain", underlying.domain), ("underlying_code", "\(underlying.code)")]
        }
        return pairs
    }
}

/// Keeps a draft for each pane, across pane switches and launches, through a `ComposerDraftStore`. The app has one
/// composer for every pane; this gives it the draft of the pane on screen (`setKey`):
/// - saved once typing pauses for `saveDelay`, and at once on `flush()`, as the app goes to the background;
/// - deleted once the draft is empty: sent, cleared or emptied by hand;
/// - on a switch to another pane, saved for the pane being left (pause or not), and the composer then shows the
///   arriving pane's draft, or nothing if it has none: text never follows to another pane. Dictation running then
///   stops, keeping what it heard for the pane left; a send in flight finishes first, so what it delivered isn't
///   kept for the pane it went to, and the switch follows once it has.
///
/// While no pane is shown (the library, a reconnect), the draft stays the last shown pane's. Photos and files stay
/// in the composer as they are (`ComposerDraftStore.Policy.keepsAttachments`). Files are read and written on a
/// queue of its own, in order.
@MainActor final class ComposerDraftPersistence {
    private let store: ComposerDraftStore
    private let composer: GhosttyComposerModel
    private let saveDelay: Duration
    private let logger: VoiceMuxLogger
    private let queue = DispatchQueue(label: "io.github.brock8503.voicemux.composer-drafts", qos: .utility)
    /// The pane the draft belongs to: the one on screen, or the last one shown.
    private var owner: ComposerDraftKey?
    /// What the store holds for `owner`, as far as this knows; nil for nothing.
    private var persisted: String?
    private var pendingSave: Task<Void, Never>?
    /// The pane that came on screen during a send, switched to once the send is done.
    private var deferredKey: ComposerDraftKey??
    private var deferredLeftPaneIsGone = false
    /// Whether `owner` has a draft the phone couldn't read when it came on screen: nothing is written over it until
    /// a read succeeds.
    private var ownerUnread = false
    /// A join made inside a draft change, not yet on screen: the pane, its own draft and the text it was joined to.
    /// The store already holds the result. It is put on screen on the next turn, or sooner by anything that reads
    /// the composer for that pane (a switch or a flush), so the text on screen never looks like an edit to it.
    private var pendingShow: (key: ComposerDraftKey, own: String, onScreen: String)?
    private var draftObservation: AnyCancellable?
    private var submittingObservation: AnyCancellable?
    private var protectedDataObservation: AnyCancellable?

    init(
        store: ComposerDraftStore,
        composer: GhosttyComposerModel,
        saveDelay: Duration = .seconds(1),
        logger: VoiceMuxLogger = .shared,
        notificationCenter: NotificationCenter = .default
    ) {
        self.store = store
        self.composer = composer
        self.saveDelay = saveDelay
        self.logger = logger
        queue.async { store.pruneExpired() }
        // `@Published` sends the new value before it lands.
        draftObservation = composer.$draft
            .dropFirst()
            .sink { [weak self] draft in self?.draftChanged(draft) }
        // A send ends before it takes what it delivered from the draft, so the switch waits for the next turn.
        submittingObservation = composer.$isSubmitting
            .removeDuplicates()
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sendEnded() }
        // Posted on the main thread, as the phone unlocks.
        protectedDataObservation = notificationCenter
            .publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.protectedDataBecameAvailable() } }
    }

    /// The pane the draft belongs to: the one on screen, or the last one shown.
    var currentKey: ComposerDraftKey? { owner }

    /// The pane now on screen, nil for none.
    /// `leftPaneIsGone`: the pane being left no longer exists (closed, or its program exited), so its text stays on
    /// screen rather than being kept for a pane that will never show again.
    func setKey(_ key: ComposerDraftKey?, leftPaneIsGone: Bool = false) {
        guard !composer.isSubmitting else {
            deferredKey = .some(key)
            deferredLeftPaneIsGone = leftPaneIsGone
            return
        }
        deferredKey = nil
        switchTo(key, leftPaneIsGone: leftPaneIsGone)
    }

    /// Saves a draft waiting for its pause now, as the app goes to the background, and returns once every write
    /// is done.
    func flush() {
        applyPendingShow()
        if pendingSave != nil, let owner {
            pendingSave?.cancel()
            pendingSave = nil
            write(composer.draft, for: owner)
        }
        queue.sync {}
    }

    /// Deletes the removed server's drafts; the draft in the composer is no longer kept for it.
    func dropServer(_ serverID: UUID) {
        if owner?.serverID == serverID {
            pendingSave?.cancel()
            pendingSave = nil
            owner = nil
            persisted = nil
        }
        queue.async { [store] in store.dropServer(serverID) }
    }

    /// Returns once every read and write asked for so far is done.
    func waitForWrites() {
        queue.sync {}
    }

    private func sendEnded() {
        guard !composer.isSubmitting, let key = deferredKey else { return }
        deferredKey = nil
        switchTo(key, leftPaneIsGone: deferredLeftPaneIsGone)
    }

    private func switchTo(_ key: ComposerDraftKey?, leftPaneIsGone: Bool) {
        guard let key, key != owner else { return }
        // A send or clear just brought the pane's own draft back: it goes on screen first, so the switch keeps it
        // for the pane rather than deleting it as emptied, and a later show doesn't add it twice.
        applyPendingShow()
        guard let previous = owner else {
            // The first pane shown: what is already written is its, else its own draft comes back.
            adopt(key)
            if composer.draft.isEmpty { show(key) } else { write(composer.draft, for: key) }
            return
        }
        pendingSave?.cancel()
        pendingSave = nil
        let text = composer.draft
        if previous.serverID == key.serverID, previous.pane == key.pane {
            // The same pane under a new key: a reconnect to a restarted tmux server, or a renamed session. What is on
            // screen stays and is kept under the new key; an unread draft under the old one is left to expire.
            let previousUnread = ownerUnread
            adopt(key)
            if !previousUnread { queue.async { [store] in store.delete(previous) } }
            if text.isEmpty { show(key) } else { write(text, for: key) }
            return
        }
        if leftPaneIsGone {
            // Nothing will show the pane left again: its text stays on screen, for the pane now focused. When that
            // pane has a draft of its own, neither is lost: its draft, a newline, then the closed pane's text.
            let previousUnread = ownerUnread
            adopt(key)
            if !previousUnread { queue.async { [store] in store.delete(previous) } }
            guard !text.isEmpty else { return show(key) }
            switch queue.sync(execute: { [store] in store.loadResult(key) }) {
            case .none:
                write(text, for: key)
            case .draft(let own):
                join(own, with: text, for: key)
            case .unreadable:
                // Kept on screen; saved for the pane once its own draft can be read and so isn't written over.
                ownerUnread = true
            }
            return
        }
        // Words heard so far stay with the pane they were dictated for.
        if composer.isDictating { composer.stopDictationImmediately() }
        if composer.draft != (persisted ?? "") { write(composer.draft, for: previous) }
        adopt(key)
        show(key)
    }

    private func adopt(_ key: ComposerDraftKey) {
        owner = key
        persisted = nil
        ownerUnread = false
    }

    /// Puts `owner`'s kept draft in the composer, or empties it.
    private func show(_ key: ComposerDraftKey) {
        let arriving = queue.sync { [store] in store.loadResult(key) }
        // Emptied first, so the last pane's held-input and dictation marks go with its text.
        if !composer.draft.isEmpty { composer.draft = "" }
        switch arriving {
        case .none:
            break
        case .unreadable:
            ownerUnread = true
        case .draft(let text):
            persisted = text
            composer.draft = text
            logger.log(.info, .app, "draftRestored", ["bytes": text.utf8.count])
        }
    }

    /// The phone unlocked: a draft it couldn't read for the pane on screen is read again, and shown if the
    /// composer is still empty.
    private func protectedDataBecameAvailable() {
        guard ownerUnread, let owner else { return }
        let result = queue.sync { [store] in store.loadResult(owner) }
        guard result != .unreadable else { return }
        ownerUnread = false
        switch result {
        case .draft(let own): join(own, with: composer.draft, for: owner)
        case .none where !composer.draft.isEmpty: write(composer.draft, for: owner)
        default: break
        }
    }

    /// A pane's own draft, read while other text is on screen (a closed pane's, or typed before the draft could be
    /// read), goes first, then a newline and that text, so neither is lost; kept together for the pane.
    /// `onScreen` is the text it joins: from a draft change, the value about to land, since the composer still holds
    /// the old one. Empty (a send or a clear) keeps the own draft alone. `later` shows the result on the next turn,
    /// for a call from inside a draft change, where the composer must not be read or set.
    private func join(_ own: String, with onScreen: String, for key: ComposerDraftKey, later: Bool = false) {
        let joined = onScreen.isEmpty ? own : own + "\n" + onScreen
        persisted = joined
        if !onScreen.isEmpty { queue.async { [store] in store.save(joined, for: key) } }
        logger.log(.info, .app, "draftRestored", ["bytes": own.utf8.count])
        guard later else {
            if composer.draft != joined { composer.draft = joined }
            return
        }
        pendingShow = (key, own, onScreen)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.applyPendingShow() }
        }
    }

    /// Puts a join made inside a draft change on screen, once. Anything typed in between joins too; a change from
    /// the saved text is saved after the pause.
    private func applyPendingShow() {
        guard let pending = pendingShow else { return }
        pendingShow = nil
        guard owner == pending.key else { return }
        let current = composer.draft
        let shown = current.isEmpty ? pending.own : pending.own + "\n" + current
        if current != shown { composer.draft = shown }
    }

    private func draftChanged(_ draft: String) {
        guard let owner else { return }
        pendingSave?.cancel()
        pendingSave = nil
        // Inside `@Published`'s send: `draft` is about to land, and the composer still holds the old text.
        if draft.isEmpty, ownerUnread {
            // A send or a clear over a draft not yet read: if it can be read now, it comes back on screen.
            write("", for: owner, later: true)
            return
        }
        guard draft != (persisted ?? "") else { return }
        if draft.isEmpty {
            write("", for: owner, later: true)
            return
        }
        pendingSave = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.pendingSave = nil
            guard let owner = self.owner else { return }
            self.write(self.composer.draft, for: owner)
        }
    }

    /// `later`: called from inside a draft change, so a join is shown on the next turn.
    private func write(_ draft: String, for key: ComposerDraftKey, later: Bool = false) {
        if ownerUnread, key == owner {
            // Never over a draft not yet read: a read that now succeeds lifts that, and the draft joins the text.
            let result = queue.sync(execute: { [store] in store.loadResult(key) })
            guard result != .unreadable else { return }
            ownerUnread = false
            if case .draft(let own) = result { return join(own, with: draft, for: key, later: later) }
        }
        persisted = draft.isEmpty ? nil : draft
        queue.async { [store] in store.save(draft, for: key) }
    }
}
