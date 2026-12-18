import Foundation

/// A place in tmux: a pane of a window of a session on a saved server. Only tmux's ids and the session's name; the
/// recorder keeps the kept places' window names and numbers beside it, and no commands or paths.
struct TmuxPlace: Codable, Hashable, Sendable {
    let serverID: UUID
    let sessionName: String
    /// tmux's window id ("@3"), which a rename or a renumber keeps.
    let windowID: String
    /// tmux's pane id ("%5").
    let paneID: String
    /// The connection the place was recorded in, the open session's workspace: two connections may show sessions
    /// of one name. Nil for a place saved before places kept it.
    var workspaceID: UUID?

    /// Whether `other` is this place: the same pane, in the same connection, or with either saved before places kept
    /// their connection, so an upgrade's places don't come back as second copies.
    func isSame(as other: TmuxPlace?) -> Bool {
        guard let other else { return false }
        return serverID == other.serverID && sessionName == other.sessionName && windowID == other.windowID
            && paneID == other.paneID
            && (workspaceID == nil || other.workspaceID == nil || workspaceID == other.workspaceID)
    }
}

/// Where the user has been, newest first, for History and Flip. Arriving at a place and staying there a second
/// keeps the place left, so a swipe through several windows keeps only where it started. Arriving at a place
/// already kept moves it to the top when it is left again.
struct TmuxPlaceHistory: Codable, Equatable, Sendable {
    /// How many places are kept.
    static let limit = 20
    /// How long a place is stayed at before the one left is kept.
    static let dwell: TimeInterval = 1

    /// An arrival not yet stayed at for `dwell`.
    struct Pending: Equatable, Sendable {
        let place: TmuxPlace
        let since: Date
    }

    /// Where the user has stayed last.
    private(set) var current: TmuxPlace?
    /// The places left, newest first, without `current`.
    private(set) var places: [TmuxPlace] = []
    /// The newest arrival, until it has had its second. Not saved.
    private(set) var pending: Pending?

    private enum CodingKeys: String, CodingKey {
        case current, places
    }

    /// Where Flip goes: the place before this one, or back to `current` while an arrival is still pending.
    var flipTarget: TmuxPlace? {
        pending == nil ? places.first : current
    }

    /// Notes an arrival at `place`: a pane, window, session or server switch, from the app or from tmux itself.
    mutating func arrive(at place: TmuxPlace, now: Date) {
        settle(now: now)
        // A topology update on the way in arrives again at the same place, and keeps its time.
        guard pending?.place.isSame(as: place) != true else { return }
        if place.isSame(as: current) {
            current = place
            pending = nil
        } else {
            pending = Pending(place: place, since: now)
        }
    }

    /// Keeps the place left once the pending arrival has had its second. Called on each arrival and by a timer.
    mutating func settle(now: Date) {
        guard let pending, now.timeIntervalSince(pending.since) >= Self.dwell else { return }
        self.pending = nil
        if let current {
            places.removeAll { $0.isSame(as: current) }
            places.insert(current, at: 0)
        }
        places.removeAll { $0.isSame(as: pending.place) }
        places = Array(places.prefix(Self.limit))
        current = pending.place
    }

    /// Drops the places `gone` matches, as when a server or session is deleted or a session ends.
    mutating func forget(where gone: (TmuxPlace) -> Bool) {
        places.removeAll(where: gone)
        if let current, gone(current) { self.current = nil }
        if let pending, gone(pending.place) { self.pending = nil }
    }
}

/// Where `TmuxPlaceHistory` is kept across launches, with its places' window labels: two values in a `UserDefaults`.
struct TmuxPlaceHistoryStore: @unchecked Sendable {
    static let key = "voicemux.tmuxPlaceHistory"
    static let labelsKey = "voicemux.tmuxPlaceLabels"

    /// The app's own. A unit test's has none, so tests can't see each other's places; a UI test's starts empty.
    static let app: TmuxPlaceHistoryStore? = {
        let store = TmuxPlaceHistoryStore(defaults: .standard)
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        let environment = VoiceMuxProcessEnvironment.current
        if environment["XCTestConfigurationFilePath"] != nil { return nil }
        if environment["VOICEMUX_UI_TESTING"] == "1" {
            store.defaults.removeObject(forKey: Self.key)
            store.defaults.removeObject(forKey: Self.labelsKey)
        }
#endif
        return store
    }()

    let defaults: UserDefaults

    /// The kept history, or an empty one when none is kept or it can't be read.
    func load() -> TmuxPlaceHistory {
        guard let data = defaults.data(forKey: Self.key) else { return TmuxPlaceHistory() }
        do {
            return try JSONDecoder().decode(TmuxPlaceHistory.self, from: data)
        } catch {
            VoiceMuxLog.error(.tmux, "placeHistory.loadFailed", error: error)
            return TmuxPlaceHistory()
        }
    }

    func save(_ history: TmuxPlaceHistory) {
        do {
            defaults.set(try JSONEncoder().encode(history), forKey: Self.key)
        } catch {
            VoiceMuxLog.error(.tmux, "placeHistory.saveFailed", error: error)
        }
    }

    /// The kept window labels, by window key; none when none are kept or they can't be read.
    func loadLabels() -> [String: TmuxPlaceRecorder.Label] {
        guard let data = defaults.data(forKey: Self.labelsKey) else { return [:] }
        do {
            return try JSONDecoder().decode([String: TmuxPlaceRecorder.Label].self, from: data)
        } catch {
            VoiceMuxLog.error(.tmux, "placeHistory.labelsLoadFailed", error: error)
            return [:]
        }
    }

    func saveLabels(_ labels: [String: TmuxPlaceRecorder.Label]) {
        do {
            defaults.set(try JSONEncoder().encode(labels), forKey: Self.labelsKey)
        } catch {
            VoiceMuxLog.error(.tmux, "placeHistory.labelsSaveFailed", error: error)
        }
    }
}
