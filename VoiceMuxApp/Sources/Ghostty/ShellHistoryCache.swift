import Foundation

/// Each pane's shell history, read ahead so the toolbar's history menu builds at once. A pane is read when it gains
/// focus and when the toolbar shows, once at a time, and again once what was read is `freshFor` old. A pane whose
/// shell runs the plugin's prompt hook (`voicemux shell-hook`) is read again each time the hook bumps the pane's
/// `@voicemux-hist`, so its timer slows to `hookedFreshFor`; any pane is read again just after Enter is sent to it,
/// and as its menu opens, which takes in what the read finds while it's open.
///
/// The history key shows only for a pane with commands to list (`showsKey(for:)`): not while the first read is
/// under way, nor for a pane running a program, nor one whose history can't be read or is empty. Once a pane has
/// shown commands, a later read that fails keeps them, so the key doesn't come and go.
///
/// A pane running something other than a shell (Claude, vim) stays so for `notAShellFor` before a timer or a view
/// asks again; it's asked at once when its app is seen to change (`paneAppChanged`) or its menu opens. Each
/// question is a round trip to tmux, and a pane can run a program for hours.
///
/// Commands are never logged; only the shell, how many were read and a failure's error are.
@MainActor
final class ShellHistoryCache: ObservableObject {
    enum State: Equatable {
        /// Nothing read yet: the menu says it's loading.
        case loading
        case loaded(ShellHistory)
        case unavailable(Unavailable)
    }

    enum Unavailable: Equatable {
        /// The pane runs a program, or a shell VoiceMux can't read the history of.
        case notAShell
        case failed
    }

    static let freshFor: TimeInterval = 30
    /// How long a pane found running a program stays so before it's asked again.
    static let notAShellFor: TimeInterval = 30
    /// How long a history stays fresh for a pane whose shell bumps `@voicemux-hist` itself.
    static let hookedFreshFor: TimeInterval = 300
    /// How long after Enter a pane is read again: time for its shell to write the command.
    static let afterEnter: Duration = .milliseconds(500)

    /// Gave up on: the pane's shell, or its history, not read in this long.
    struct TimedOut: Error {}

    /// How many commands a read asks for, Settings' Shell History. A change drops what was read at the old limit and
    /// reads those panes again; a read under way then is thrown away when it ends, and its pane read again.
    @Published var historyLimit: Int {
        didSet {
            guard historyLimit != oldValue else { return }
            let loaded = states.keys.filter { if case .loaded = states[$0] { true } else { false } }
            VoiceMuxLog.info(.terminal, "shellHistory.limitChanged", [
                "limit": historyLimit, "dropped": loaded.count,
            ])
            for pane in loaded {
                let hadKey = showsKey(for: pane)
                states[pane] = nil
                readAt[pane] = nil
                if hadKey { keepsKeyWhileRereading.insert(pane) }
                refresh(pane)
            }
        }
    }
    private let timeout: Duration
    private let now: () -> Date
    private let paneCurrentCommand: (TmuxPaneID) async throws -> String
    private let read: (ShellHistoryShell, Int) async throws -> ShellHistory
    @Published private var states: [TmuxPaneID: State] = [:] {
        didSet {
            for pane in Set(states.keys).union(oldValue.keys) where states[pane] != oldValue[pane] {
                versions[pane, default: 0] += 1
            }
            keepsKeyWhileRereading.subtract(states.keys)
        }
    }
    /// Panes a limit change is reading again that showed the key: it stays, the menu saying it's loading, so the
    /// keys after it don't close up and open again. The re-read's outcome decides from then on.
    private var keepsKeyWhileRereading: Set<TmuxPaneID> = []
    private var readAt: [TmuxPaneID: Date] = [:]
    /// When each pane's last read ended, however it ended.
    private var askedAt: [TmuxPaneID: Date] = [:]
    private var reading: Set<TmuxPaneID> = []
    /// Panes asked to read again while a read was under way: read again once it ends.
    private var readAgain: Set<TmuxPaneID> = []
    /// Panes whose shell has bumped `@voicemux-hist`.
    @Published private(set) var hookedPanes: Set<TmuxPaneID> = []
    private var versions: [TmuxPaneID: Int] = [:]
    private var delayedRefreshes: [TmuxPaneID: Task<Void, Never>] = [:]

    init(
        limit: Int = ShellHistory.defaultLimit,
        timeout: Duration = .seconds(10),
        now: @escaping () -> Date = Date.init,
        paneCurrentCommand: @escaping (TmuxPaneID) async throws -> String,
        read: @escaping (ShellHistoryShell, Int) async throws -> ShellHistory
    ) {
        self.historyLimit = limit
        self.timeout = timeout
        self.now = now
        self.paneCurrentCommand = paneCurrentCommand
        self.read = read
    }

    func state(for pane: TmuxPaneID) -> State {
        states[pane] ?? .loading
    }

    /// Goes up each time what `pane` shows changes, so an open menu knows to rebuild.
    func version(for pane: TmuxPaneID) -> Int {
        versions[pane] ?? 0
    }

    /// Whether the history key shows for `pane`: only when it has commands to list.
    func showsKey(for pane: TmuxPaneID?) -> Bool {
        guard let pane else { return false }
        if keepsKeyWhileRereading.contains(pane) { return true }
        guard case .loaded(let history) = states[pane] else { return false }
        return !history.entries.isEmpty
    }

    /// `items` as the toolbar or composer row shows them for `pane`: without the history key while it has no
    /// commands to list, so the keys after it close up.
    func shownItems(_ items: [InputSurfaceItem], pane: TmuxPaneID?) -> [InputSurfaceItem] {
        guard !showsKey(for: pane) else { return items }
        return items.filter { !Self.isHistoryKey($0) }
    }

    nonisolated static func isHistoryKey(_ item: InputSurfaceItem) -> Bool {
        if case .key(.history) = item.action { true } else { false }
    }

    /// Whether `pane`'s shell runs the plugin's prompt hook.
    func hasHook(_ pane: TmuxPaneID) -> Bool {
        hookedPanes.contains(pane)
    }

    /// How long until `pane` is worth reading again: a loaded history once it's stale, anything else soon, as the
    /// pane may come back to its prompt or the server answer.
    func nextPrefetch(_ pane: TmuxPaneID) -> Duration {
        switch states[pane] {
        case .loaded: .seconds(freshFor(pane))
        case .unavailable(.notAShell): .seconds(Self.notAShellFor)
        case .unavailable(.failed): .seconds(Self.retryAfter)
        case .loading, nil: .seconds(1)
        }
    }

    private func freshFor(_ pane: TmuxPaneID) -> TimeInterval {
        hookedPanes.contains(pane) ? Self.hookedFreshFor : Self.freshFor
    }

    /// Keeps `pane`'s history current while a toolbar that can show its key is on screen, whether the key shows
    /// or not: reads it ahead, and again once stale or missing. Ends when the calling task is cancelled.
    func follow(_ pane: TmuxPaneID?) async {
        guard let pane else { return }
        var caller = PrefetchCaller.followStart
        while !Task.isCancelled {
            prefetch(pane, caller: caller)
            caller = .followTimer
            try? await Task.sleep(for: nextPrefetch(pane))
        }
    }

    /// The pane's `@voicemux-hist` as tmux reports it. Any value but an empty one means its shell ran a command
    /// (or showed a prompt), so the pane is read again.
    func historyBumped(_ pane: TmuxPaneID, value: String) {
        guard !value.isEmpty else { return }
        if hookedPanes.insert(pane).inserted {
            VoiceMuxLog.info(.terminal, "shellHistory.hooked", ["pane": pane.rawValue])
        }
        refresh(pane)
    }

    /// Enter was sent to `pane`: it's read again shortly, once its shell has had time to write the command. Enter
    /// sent again before then puts the read off again.
    func enterSent(_ pane: TmuxPaneID, after delay: Duration = ShellHistoryCache.afterEnter) {
        guard case .loaded = states[pane] else { return }
        delayedRefreshes[pane]?.cancel()
        delayedRefreshes[pane] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.delayedRefreshes[pane] = nil
            self.refresh(pane)
        }
    }

    static let retryAfter: TimeInterval = 5

    /// Reads `pane`'s history unless what's here is fresh or a read is under way. A pane found running a program
    /// isn't asked again until `notAShellFor` has passed, nor one whose read failed until `retryAfter` has, so a
    /// view that asks each time it's rebuilt (as often as every frame) can't keep tmux asked back to back.
    func prefetch(_ pane: TmuxPaneID, caller: PrefetchCaller = .other) {
        guard !reading.contains(pane) else { return }
        switch states[pane] {
        case .loaded:
            if let readAt = readAt[pane], now().timeIntervalSince(readAt) < freshFor(pane) { return }
        case .unavailable(let why):
            let wait = why == .notAShell ? Self.notAShellFor : Self.retryAfter
            if let askedAt = askedAt[pane], now().timeIntervalSince(askedAt) < wait {
                suppressed[pane, default: [:]][caller, default: 0] += 1
                return
            }
        case .loading, nil:
            break
        }
        refresh(pane)
    }

    /// Who asked for a prefetch, so a log of the ones held back names what keeps asking.
    enum PrefetchCaller: String, Comparable {
        /// The toolbar's `follow` as it starts: asked again each time its view's task restarts.
        case followStart = "follow_start"
        /// `follow`'s own timer.
        case followTimer = "follow_timer"
        /// The shortcut palette's History tab as it shows.
        case palette
        case other

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Prefetches held back since each pane's last read, by who asked; logged (debug) as the next read starts.
    private(set) var suppressed: [TmuxPaneID: [PrefetchCaller: Int]] = [:]

    /// The app in `pane` changed (a program started or ended): what was found there may no longer hold, so it's
    /// asked again now. A pane never read is left to its first prefetch.
    func paneAppChanged(_ pane: TmuxPaneID) {
        guard states[pane] != nil else { return }
        refresh(pane)
    }

    /// Reads `pane`'s history again, fresh or not; asked while a read is under way, once more after it, since the
    /// history may have changed since that read began. What's here shows until it ends.
    func refresh(_ pane: TmuxPaneID) {
        guard reading.insert(pane).inserted else {
            readAgain.insert(pane)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let outcome = await load(pane)
            // Both asks are for one more read: take the pending one too, so it doesn't bring a third.
            let askedAgain = readAgain.remove(pane) != nil
            if outcome == .readAtAnotherLimit || askedAgain { refresh(pane) }
        }
    }

    /// What a failed read leaves: the commands shown already, if any, so the key and menu stay; else `failed`.
    private func failed(_ pane: TmuxPaneID) {
        readAt[pane] = nil
        if case .loaded(let history) = states[pane], !history.entries.isEmpty { return }
        if states[pane] != .unavailable(.failed) { states[pane] = .unavailable(.failed) }
    }

    private enum LoadOutcome {
        case done
        /// The limit changed while the pane was read; nothing was kept.
        case readAtAnotherLimit
    }

    private func load(_ pane: TmuxPaneID) async -> LoadOutcome {
        defer {
            reading.remove(pane)
            askedAt[pane] = now()
        }
        if let held = suppressed.removeValue(forKey: pane) {
            VoiceMuxLog.debug(.terminal, "shellHistory.prefetchSuppressed", [
                "pane": pane.rawValue, "count": held.values.reduce(0, +),
                "callers": held.sorted { $0.key < $1.key }.map { "\($0.key.rawValue):\($0.value)" }.joined(separator: ","),
            ])
        }
        VoiceMuxLog.info(.terminal, "shellHistory.reading", ["pane": pane.rawValue])
        let command: String
        do {
            command = try await withTimeout { try await self.paneCurrentCommand(pane) }
        } catch {
            VoiceMuxLog.log(Self.shellLookupFailureLevel(error), .terminal, "shellHistory.shellLookupFailed", pairs: [],
                            error: error)
            failed(pane)
            return .done
        }
        guard let shell = ShellHistoryShell(paneCurrentCommand: command) else {
            VoiceMuxLog.info(.terminal, "shellHistory.notAShell", ["pane": pane.rawValue])
            if states[pane] != .unavailable(.notAShell) { states[pane] = .unavailable(.notAShell) }
            readAt[pane] = nil
            return .done
        }
        let limit = historyLimit
        let started = ContinuousClock.now
        do {
            let history = try await withTimeout { try await self.read(shell, limit) }
            let elapsed = ContinuousClock.now - started
            guard limit == historyLimit else {
                VoiceMuxLog.info(.terminal, "shellHistory.readAtAnotherLimit", [
                    "pane": pane.rawValue, "limit": limit, "now": historyLimit,
                ])
                return .readAtAnotherLimit
            }
            VoiceMuxLog.info(.terminal, "shellHistory.cached", [
                "pane": pane.rawValue, "shell": shell.rawValue, "entries": history.entries.count,
                "ms": Int(elapsed / .milliseconds(1)), "hooked": hookedPanes.contains(pane),
            ])
            states[pane] = .loaded(history)
            readAt[pane] = now()
        } catch {
            VoiceMuxLog.error(.terminal, "shellHistory.cacheReadFailed", ["shell": shell.rawValue], error: error)
            guard limit == historyLimit else { return .readAtAnotherLimit }
            failed(pane)
        }
        return .done
    }

    /// How a failed lookup of a pane's shell is logged: a pane that has gone (closed, or not yet known while the
    /// session attaches) is routine, so it's debug; anything else is an error.
    nonisolated static func shellLookupFailureLevel(_ error: any Error) -> VoiceMuxLogLevel {
        (error as? TmuxSessionController.PaneCurrentDirectoryError) == .paneUnavailable ? .debug : .error
    }

    /// `operation`'s result, or `TimedOut` once `timeout` passes without one.
    private func withTimeout<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let timeout = timeout
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            let work = Task { @MainActor in
                let result: Result<T, Error>
                do { result = .success(try await operation()) } catch { result = .failure(error) }
                if once.claim() { continuation.resume(with: result) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard once.claim() else { return }
                work.cancel()
                continuation.resume(throwing: TimedOut())
            }
        }
    }

    /// Lets the first of the operation and its timeout finish, and only it.
    @MainActor
    private final class Once {
        private var claimed = false

        func claim() -> Bool {
            defer { claimed = true }
            return !claimed
        }
    }
}
