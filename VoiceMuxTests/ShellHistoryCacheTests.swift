import XCTest

@testable import VoiceMux

/// The history menu builds from what's already read: each pane's history is fetched ahead, once at a time, and
/// kept until it's stale.
@MainActor
final class ShellHistoryCacheTests: XCTestCase {
    private let pane: TmuxPaneID = 1
    private let other: TmuxPaneID = 2

    func testAPrefetchReadsThePanesShellOnceAtATime() async throws {
        let reader = Reader(commands: ["ls", "git status"])
        let cache = reader.cache()

        XCTAssertEqual(cache.state(for: pane), .loading, "nothing read yet")
        cache.prefetch(pane)
        cache.prefetch(pane)
        try await reader.waitForReads(1)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["git status", "ls"])))
        XCTAssertEqual(reader.reads, [.zsh])
    }

    func testEachPaneHasItsOwnHistory() async throws {
        let reader = Reader(commands: ["ls"])
        reader.shells = [pane: "zsh", other: "-bash"]
        let cache = reader.cache()

        cache.prefetch(pane)
        cache.prefetch(other)
        try await waitUntil { cache.state(for: self.pane) != .loading && cache.state(for: self.other) != .loading }

        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["ls"])))
        XCTAssertEqual(cache.state(for: other), .loaded(ShellHistory(shell: .bash, entries: ["ls"])))
    }

    /// A pane running something other than a shell has no history to show; nothing is read.
    func testAPaneRunningAProgramIsNotAShell() async throws {
        let reader = Reader(commands: ["ls"])
        reader.shells = [pane: "vim"]
        let cache = reader.cache()

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        XCTAssertEqual(cache.state(for: pane), .unavailable(.notAShell))
        XCTAssertEqual(reader.reads, [])
    }

    func testAFailedReadIsUnavailableAndTheNextPrefetchTriesAgain() async throws {
        let reader = Reader(commands: ["ls"])
        reader.fails = true
        let cache = reader.cache()

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.state(for: pane), .unavailable(.failed))

        reader.fails = false
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
    }

    /// A loaded history is kept, and shown, while it's fresh; a prefetch after that reads again, and the old
    /// history shows until the new one arrives.
    func testALoadedHistoryIsReadAgainOnlyOnceStale() async throws {
        let reader = Reader(commands: ["ls"])
        var now = Date(timeIntervalSince1970: 0)
        let cache = reader.cache(now: { now })

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        now += ShellHistoryCache.freshFor - 1
        cache.prefetch(pane)
        XCTAssertEqual(reader.reads.count, 1)

        reader.commands = ["ls", "make"]
        now += 2
        cache.prefetch(pane)
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["ls"])))
        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["make", "ls"])) }
    }

    /// After a command is picked it will likely run, so the next open should see it: the pane is read again.
    func testRefreshReadsAgainWhileFresh() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        cache.refresh(pane)
        try await reader.waitForReads(2)
    }

    /// A lookup or read that never answers ends as a failure, so the menu doesn't say it's loading forever and
    /// the next prefetch tries again.
    func testAReadThatNeverAnswersFailsAfterTheTimeout() async throws {
        let cache = ShellHistoryCache(
            timeout: .milliseconds(50),
            paneCurrentCommand: { _ in
                try await Task.sleep(for: .seconds(60))
                return "zsh"
            },
            read: { shell, _ in ShellHistory(shell: shell, entries: []) }
        )

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        XCTAssertEqual(cache.state(for: pane), .unavailable(.failed))
    }

    /// The key reads its pane again soon after a failure, and only once a loaded history is stale.
    func testTheNextPrefetchComesSoonAfterAFailureAndLateAfterALoad() async throws {
        let reader = Reader(commands: ["ls"])
        reader.fails = true
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.retryAfter))

        reader.fails = false
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.freshFor))
    }

    // MARK: Helpers

    @MainActor
    private final class Reader {
        var commands: [String]
        var shells: [TmuxPaneID: String] = [:]
        var fails = false
        private(set) var reads: [ShellHistoryShell] = []

        init(commands: [String]) {
            self.commands = commands
        }

        func cache(now: @escaping () -> Date = Date.init) -> ShellHistoryCache {
            ShellHistoryCache(
                limit: 50,
                now: now,
                paneCurrentCommand: { [unowned self] pane in self.shells[pane] ?? "zsh" },
                read: { [unowned self] shell, limit in
                    self.reads.append(shell)
                    if self.fails { throw URLError(.timedOut) }
                    return ShellHistory(shell: shell, entries: ShellHistory.recent(self.commands, limit: limit))
                }
            )
        }

        func waitForReads(_ count: Int) async throws {
            for _ in 0..<200 where reads.count < count {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(reads.count, count)
        }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
