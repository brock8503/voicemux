import Foundation

/// Each pane's shell history, read ahead so the toolbar's history menu builds at once: a SwiftUI menu doesn't
/// change while it's open, so whatever it shows must already be here when it opens. A pane is read when it gains
/// focus and when the toolbar shows, once at a time, and again once what was read is `freshFor` old.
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
                states[pane] = nil
                readAt[pane] = nil
                refresh(pane)
            }
        }
    }
    private let timeout: Duration
    private let now: () -> Date
    private let paneCurrentCommand: (TmuxPaneID) async throws -> String
    private let read: (ShellHistoryShell, Int) async throws -> ShellHistory
    @Published private var states: [TmuxPaneID: State] = [:]
    private var readAt: [TmuxPaneID: Date] = [:]
    private var reading: Set<TmuxPaneID> = []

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

    /// How long until `pane` is worth reading again: a loaded history once it's stale, anything else soon, as the
    /// pane may come back to its prompt or the server answer.
    func nextPrefetch(_ pane: TmuxPaneID) -> Duration {
        switch states[pane] {
        case .loaded: .seconds(Self.freshFor)
        case .unavailable: .seconds(Self.retryAfter)
        case .loading, nil: .seconds(1)
        }
    }

    static let retryAfter: TimeInterval = 5

    /// Reads `pane`'s history unless what's here is fresh or a read is under way.
    func prefetch(_ pane: TmuxPaneID) {
        if case .loaded = states[pane], let readAt = readAt[pane], now().timeIntervalSince(readAt) < Self.freshFor {
            return
        }
        refresh(pane)
    }

    /// Reads `pane`'s history again, fresh or not, unless a read is under way. What's here shows until it ends.
    func refresh(_ pane: TmuxPaneID) {
        guard reading.insert(pane).inserted else { return }
        Task { [weak self] in
            guard let self, await load(pane) == .readAtAnotherLimit else { return }
            refresh(pane)
        }
    }

    private enum LoadOutcome {
        case done
        /// The limit changed while the pane was read; nothing was kept.
        case readAtAnotherLimit
    }

    private func load(_ pane: TmuxPaneID) async -> LoadOutcome {
        defer { reading.remove(pane) }
        VoiceMuxLog.info(.terminal, "shellHistory.reading", ["pane": pane.rawValue])
        let command: String
        do {
            command = try await withTimeout { try await self.paneCurrentCommand(pane) }
        } catch {
            VoiceMuxLog.error(.terminal, "shellHistory.shellLookupFailed", error: error)
            states[pane] = .unavailable(.failed)
            return .done
        }
        guard let shell = ShellHistoryShell(paneCurrentCommand: command) else {
            VoiceMuxLog.info(.terminal, "shellHistory.notAShell", ["pane": pane.rawValue])
            states[pane] = .unavailable(.notAShell)
            readAt[pane] = nil
            return .done
        }
        let limit = historyLimit
        do {
            let history = try await withTimeout { try await self.read(shell, limit) }
            guard limit == historyLimit else {
                VoiceMuxLog.info(.terminal, "shellHistory.readAtAnotherLimit", [
                    "pane": pane.rawValue, "limit": limit, "now": historyLimit,
                ])
                return .readAtAnotherLimit
            }
            VoiceMuxLog.info(.terminal, "shellHistory.cached", [
                "pane": pane.rawValue, "shell": shell.rawValue, "entries": history.entries.count,
            ])
            states[pane] = .loaded(history)
            readAt[pane] = now()
        } catch {
            VoiceMuxLog.error(.terminal, "shellHistory.cacheReadFailed", ["shell": shell.rawValue], error: error)
            guard limit == historyLimit else { return .readAtAnotherLimit }
            states[pane] = .unavailable(.failed)
            readAt[pane] = nil
        }
        return .done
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
