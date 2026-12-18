import Combine
import Foundation

/// Records where the user goes in tmux into a `TmuxPlaceHistory`, settles each arrival after its dwell, and keeps
/// the history across launches.
@MainActor
final class TmuxPlaceRecorder: ObservableObject {
    /// The app's own; nil in unit tests, as its store is, and in UI tests unless one sets
    /// `VOICEMUX_UI_TEST_PLACE_HISTORY`, so the others' navigation menus open where they expect.
    static let app: TmuxPlaceRecorder? = {
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        let environment = VoiceMuxProcessEnvironment.current
        if environment["VOICEMUX_UI_TESTING"] == "1", environment["VOICEMUX_UI_TEST_PLACE_HISTORY"] != "1" {
            return nil
        }
#endif
        return TmuxPlaceHistoryStore.app.map { TmuxPlaceRecorder(store: $0) }
    }()

    /// What a view observes: the app's own, or one that never records.
    static let observed: TmuxPlaceRecorder = app ?? TmuxPlaceRecorder(store: nil)

    /// A window's name and number as last seen, for a place whose session isn't open. Saved for the kept places
    /// only, so a place reads by its window after a relaunch.
    struct Label: Codable, Equatable {
        let name: String
        let index: Int?
    }

    @Published private(set) var history: TmuxPlaceHistory
    /// By `TmuxPlace.windowKey`.
    private(set) var labels: [String: Label]
    /// The labels last saved: the kept places' only.
    private var savedLabels: [String: Label]
    private let store: TmuxPlaceHistoryStore?
    private let now: () -> Date
    private var settling: Task<Void, Never>?
    /// The trip `go(to:)` is on, which a newer one replaces.
    var trip: Task<Void, Never>?

    init(store: TmuxPlaceHistoryStore?, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
        history = store?.load() ?? TmuxPlaceHistory()
        labels = store?.loadLabels() ?? [:]
        savedLabels = labels
    }

    /// Notes an arrival at `place`, and settles it once it has had its dwell.
    func arrive(at place: TmuxPlace) {
        var next = history
        next.arrive(at: place, now: now())
        // The root reports the screen often; the same place again changes nothing and keeps its timer.
        guard next != history else { return }
        commit(next)
        guard next.pending != nil else { return }
        settling?.cancel()
        settling = Task { [weak self] in
            // A little past the dwell, so the clock read on waking is past it too.
            try? await Task.sleep(for: .seconds(TmuxPlaceHistory.dwell + 0.05))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }

    func settle() {
        var next = history
        next.settle(now: now())
        commit(next)
    }

    /// Drops the places `gone` matches.
    func forget(where gone: (TmuxPlace) -> Bool) {
        var next = history
        next.forget(where: gone)
        commit(next)
    }

    /// Notes the names and numbers of a session's windows, by window key.
    func label(_ seen: [String: Label]) {
        labels.merge(seen) { _, new in new }
        saveLabels()
    }

    /// Saves the kept places' labels when they changed.
    private func saveLabels() {
        guard let store else { return }
        let kept = Set(([history.current].compactMap { $0 } + history.places).map(\.windowKey))
        let next = labels.filter { kept.contains($0.key) }
        guard next != savedLabels else { return }
        savedLabels = next
        store.saveLabels(next)
    }

    /// Publishes `next`, and saves it when what is kept changed.
    private func commit(_ next: TmuxPlaceHistory) {
        guard next != history else { return }
        let kept = next.current != history.current || next.places != history.places
        history = next
        guard kept else { return }
        store?.save(next)
        saveLabels()
    }
}
