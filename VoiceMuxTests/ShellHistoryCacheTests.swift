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
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.state(for: pane), .unavailable(.failed))

        reader.fails = false
        clock += ShellHistoryCache.retryAfter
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
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.retryAfter))

        reader.fails = false
        clock += ShellHistoryCache.retryAfter
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.freshFor))
    }

    /// Settings' limit changes the next read, and what was read at the old one goes at once, so the header's
    /// "last N" never sits over a list read at another N.
    func testAChangedLimitDropsWhatWasReadAndReadsAgainWithIt() async throws {
        let reader = Reader(commands: ["ls", "make", "git status"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        cache.historyLimit = 2

        XCTAssertEqual(cache.historyLimit, 2)
        XCTAssertNotEqual(
            cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["git status", "make", "ls"])),
            "the history read at 50 is still held"
        )
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["git status", "make"])))
        XCTAssertEqual(reader.limits, [50, 2])
    }

    /// The key stays while a limit change reads the pane again, its menu saying it's loading, so the keys after it
    /// don't close up and open again. A re-read that finds nothing to list then hides it.
    func testTheKeyStaysWhileALimitChangeReadsAgain() async throws {
        let reader = Reader(commands: ["ls", "make", "git status"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertTrue(cache.showsKey(for: pane))
        reader.delay = .milliseconds(150)

        cache.historyLimit = 2

        XCTAssertEqual(cache.state(for: pane), .loading)
        XCTAssertTrue(cache.showsKey(for: pane), "the key went while the pane was read again")
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["git status", "make"])))
        XCTAssertTrue(cache.showsKey(for: pane))

        reader.shells = [pane: "vim"]
        cache.historyLimit = 3
        XCTAssertTrue(cache.showsKey(for: pane))
        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertFalse(cache.showsKey(for: pane), "a pane with nothing to list kept its key")
        XCTAssertFalse(cache.showsKey(for: other), "a pane never read shows no key")
    }

    /// A read under way when the limit changes ends at the old limit: it's thrown away and the pane read again.
    func testAReadUnderWayWhenTheLimitChangesIsThrownAway() async throws {
        let reader = Reader(commands: ["ls", "make", "git status"])
        reader.delay = .milliseconds(100)
        let cache = reader.cache()
        cache.prefetch(pane)
        try await reader.waitForReads(1)

        cache.historyLimit = 2

        try await waitUntil { cache.state(for: self.pane) != .loading }
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["git status", "make"])))
        XCTAssertEqual(reader.limits, [50, 2])
    }

    /// A loaded pane mid-refresh when the limit changes is read once more at the new limit, not twice: the read
    /// under way is thrown away and read again, which covers the change's own request for it.
    func testALimitChangeDuringARefreshReadsOnceMore() async throws {
        let reader = Reader(commands: ["ls", "make", "git status"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        reader.delay = .milliseconds(100)
        cache.refresh(pane)
        try await reader.waitForReads(2)

        cache.historyLimit = 2

        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["git status", "make"])) }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(reader.limits, [50, 50, 2], "a read more than the change needs")
    }

    /// Setting the limit it already has keeps what's read.
    func testTheSameLimitKeepsWhatWasRead() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }

        cache.historyLimit = 50

        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["ls"])))
        XCTAssertEqual(reader.limits, [50])
    }

    // MARK: Helpers

    @MainActor
    /// A pane running a program (Claude, for hours) isn't asked about again by every prefetch, however often a
    /// view or timer asks: only once `notAShellFor` has passed, its app changes or its menu opens.
    func testAPaneRunningAProgramIsAskedAboutAgainOnlyWhenItMayHaveChanged() async throws {
        let reader = Reader(commands: ["ls"])
        reader.shells = [pane: "claude"]
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .unavailable(.notAShell) }
        XCTAssertEqual(reader.lookups, 1)
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.notAShellFor))
        let version = cache.version(for: pane)
        for _ in 0..<50 {
            cache.prefetch(pane)
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.lookups, 1, "prefetches asked tmux again about a pane running a program")

        clock += ShellHistoryCache.notAShellFor
        cache.prefetch(pane)
        try await waitUntil { reader.lookups == 2 }
        XCTAssertEqual(cache.version(for: pane), version, "finding the same program again changed what shows")

        reader.shells = [pane: "zsh"]
        cache.paneAppChanged(pane)
        try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
        XCTAssertEqual(reader.lookups, 3)
    }

    /// A pane whose read failed isn't asked again by every prefetch either, only once `retryAfter` has passed.
    func testAFailedPaneIsAskedAgainOnlyAfterTheRetryWait() async throws {
        let reader = Reader(commands: ["ls"])
        reader.fails = true
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })

        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .unavailable(.failed) }
        for _ in 0..<50 {
            cache.prefetch(pane)
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.lookups, 1, "prefetches asked again straight after a failure")

        clock += ShellHistoryCache.retryAfter
        cache.prefetch(pane)
        try await waitUntil { reader.lookups == 2 }
    }

    /// A session whose connection to tmux is lost isn't asked again every `retryAfter`: its screen stays mounted
    /// behind the one shown, and its timer asked the dead controller every five seconds for as long as the app was
    /// open. It's asked again once the session has another connection; a topology replayed from the dead one, as
    /// the root does each time it wires the screen, isn't one.
    func testALostConnectionIsNotAskedAgainUntilTheSessionReconnects() async throws {
        for lost in [TmuxSessionController.PaneCurrentDirectoryError.connectionLost, .sessionUnavailable] {
            let reader = Reader(commands: ["ls"])
            reader.lookupError = lost
            var clock = Date(timeIntervalSince1970: 1_000)
            let cache = reader.cache(now: { clock })

            cache.prefetch(pane)
            try await waitUntil { cache.state(for: self.pane) == .unavailable(.failed) }
            for _ in 0..<5 {
                clock += ShellHistoryCache.retryAfter
                cache.prefetch(pane, caller: .followTimer)
                cache.prefetch(other, caller: .followTimer)
                await Task.yield()
            }
            cache.keepPanes([pane, other])
            cache.attached(to: nil)
            cache.prefetch(pane, caller: .followTimer)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(reader.lookups, 1, "\(lost): asked a lost connection again")

            reader.lookupError = nil
            reader.connection = 2
            cache.prefetch(pane, caller: .followTimer)
            cache.prefetch(other, caller: .followTimer)
            try await waitUntil { cache.state(for: self.pane) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
            try await waitUntil { cache.state(for: self.other) == .loaded(ShellHistory(shell: .zsh, entries: ["ls"])) }
        }
    }

    /// Only the session on screen keeps its focused pane read: the screens behind it can't use their history key,
    /// and each of their reads is a round trip to the server.
    func testOnlyTheShownSessionFollowsItsFocusedPane() {
        let history = InputSurfaceItem(id: "hist", label: "hist", symbol: nil, origin: .builtIn, action: .key(.history))
        let escape = InputSurfaceItem(id: "esc", label: "esc", symbol: nil, origin: .builtIn, action: .key(.escape))

        XCTAssertEqual(ShellHistoryCache.followedPane(isSelected: true, items: [escape, history], focusedPane: pane), pane)
        XCTAssertNil(ShellHistoryCache.followedPane(isSelected: false, items: [escape, history], focusedPane: pane))
        XCTAssertNil(ShellHistoryCache.followedPane(isSelected: true, items: [escape], focusedPane: pane))
        XCTAssertNil(ShellHistoryCache.followedPane(isSelected: true, items: [history], focusedPane: nil))
    }

    /// A session shown again reads its pane at once, though what was read is still within `freshFor`: nothing kept
    /// it read while hidden. A read already under way is enough, and a lost connection isn't asked.
    func testASessionShownAgainReadsItsPaneAtOnce() async throws {
        let reader = Reader(commands: ["ls"])
        let clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["ls"]) }

        reader.commands.append("make")
        cache.prefetch(pane)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.lookups, 1, "fresh, so a prefetch doesn't read")
        cache.shown(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["make", "ls"]) }
        XCTAssertEqual(reader.lookups, 2)

        reader.delay = .milliseconds(50)
        cache.shown(pane)
        cache.shown(pane)
        try await waitUntil { reader.reads.count == 3 }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reader.lookups, 3, "a read under way is enough")

        reader.delay = nil
        reader.lookupError = TmuxSessionController.PaneCurrentDirectoryError.connectionLost
        cache.shown(pane)
        try await waitUntil { reader.lookups == 4 }
        try await Task.sleep(for: .milliseconds(30))
        cache.shown(pane)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.lookups, 4, "a lost connection isn't asked")
    }

    /// Prefetches held back are counted by who asked, so the next read's log names what kept asking, and the
    /// count starts over with that read.
    func testHeldBackPrefetchesAreCountedByWhoAsked() async throws {
        let reader = Reader(commands: ["ls"])
        reader.shells = [pane: "claude"]
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = reader.cache(now: { clock })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .unavailable(.notAShell) }

        for _ in 0..<3 { cache.prefetch(pane, caller: .followStart) }
        cache.prefetch(pane, caller: .palette)
        XCTAssertEqual(cache.suppressed[pane], [.followStart: 3, .palette: 1])
        XCTAssertNil(cache.suppressed[other])

        clock += ShellHistoryCache.notAShellFor
        cache.prefetch(pane, caller: .followTimer)
        try await waitUntil { reader.lookups == 2 }
        XCTAssertNil(cache.suppressed[pane], "the count didn't start over with the read")
    }

    /// An app change in a pane never read leaves it to its first prefetch.
    func testAnAppChangeInAPaneNeverReadAsksNothing() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.paneAppChanged(pane)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.lookups, 0)
    }

    /// A pane that has gone is routine and logged at debug; any other failure to find a pane's shell is an error.
    func testALookupOfAPaneThatHasGoneIsLoggedAtDebug() {
        typealias Failure = TmuxSessionController.PaneCurrentDirectoryError
        XCTAssertEqual(ShellHistoryCache.shellLookupFailureLevel(Failure.paneUnavailable), .debug)
        XCTAssertEqual(ShellHistoryCache.shellLookupFailureLevel(Failure.connectionLost), .error)
        XCTAssertEqual(ShellHistoryCache.shellLookupFailureLevel(ShellHistoryCache.TimedOut()), .error)
        XCTAssertEqual(ShellHistoryCache.shellLookupFailureLevel(URLError(.timedOut)), .error)
    }

    @MainActor private final class Reader {
        var commands: [String]
        var shells: [TmuxPaneID: String] = [:]
        var fails = false
        /// What asking tmux for a pane's command throws, if anything.
        var lookupError: (any Error)?
        /// The connection the lookups go to.
        var connection = 1
        /// How long each read takes, after it's counted.
        var delay: Duration?
        private(set) var reads: [ShellHistoryShell] = []
        /// How many times a pane's command was asked of tmux.
        private(set) var lookups = 0
        /// The limit each read asked for.
        private(set) var limits: [Int] = []

        init(commands: [String]) {
            self.commands = commands
        }

        func cache(now: @escaping () -> Date = Date.init) -> ShellHistoryCache {
            ShellHistoryCache(
                limit: 50,
                now: now,
                paneCurrentCommand: { [unowned self] pane in
                    self.lookups += 1
                    if let error = self.lookupError { throw error }
                    return self.shells[pane] ?? "zsh"
                },
                connection: { [unowned self] in self.connection },
                read: { [unowned self] shell, limit in
                    self.reads.append(shell)
                    self.limits.append(limit)
                    if let delay = self.delay { try await Task.sleep(for: delay) }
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

/// Instant history: a pane's prompt hook bumping `@voicemux-hist`, Enter sent to it and opening its menu each read
/// it again; the history key shows only with commands to list.
extension ShellHistoryCacheTests {
    private func loaded(_ commands: [String], _ shell: ShellHistoryShell = .zsh) -> ShellHistoryCache.State {
        .loaded(ShellHistory(shell: shell, entries: commands))
    }

    func testABumpReadsThePaneAgainAndSlowsItsTimer() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["ls"]) }
        XCTAssertFalse(cache.hasHook(pane))
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.freshFor))

        reader.commands.append("make test")
        cache.historyBumped(pane, value: "4242-1")

        try await waitUntil { cache.state(for: self.pane) == self.loaded(["make test", "ls"]) }
        XCTAssertEqual(reader.reads.count, 2)
        XCTAssertTrue(cache.hasHook(pane))
        XCTAssertFalse(cache.hasHook(other))
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.hookedFreshFor))
    }

    /// tmux reports every pane's value as the subscription starts: an empty one is a shell without the hook.
    func testAnEmptyValueIsNoHookAndNoRead() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.historyBumped(pane, value: "")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(reader.reads, [])
        XCTAssertFalse(cache.hasHook(pane))
    }

    /// A bump while a read is under way may have come after the read looked: the pane is read once more after it.
    func testABumpDuringAReadReadsOnceMoreAfterIt() async throws {
        let reader = Reader(commands: ["ls"])
        reader.delay = .milliseconds(100)
        let cache = reader.cache()
        cache.refresh(pane)
        try await reader.waitForReads(1)
        reader.commands.append("make test")
        cache.historyBumped(pane, value: "1-1")
        cache.historyBumped(pane, value: "1-2")

        try await waitUntil { cache.state(for: self.pane) == self.loaded(["make test", "ls"]) }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reader.reads.count, 2, "the bumps during the read make one more")
    }

    func testEnterReadsTheShellPaneAgainShortlyAfter() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["ls"]) }

        reader.commands.append("make test")
        cache.enterSent(pane, after: .milliseconds(80))
        cache.enterSent(pane, after: .milliseconds(80))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(reader.reads.count, 1, "not before the delay")
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["make test", "ls"]) }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reader.reads.count, 2, "Enter twice in a row reads once")
    }

    /// Enter in a pane not known to be at a shell prompt, such as one running vim, reads nothing.
    func testEnterInAPaneThatIsNotAShellReadsNothing() async throws {
        let reader = Reader(commands: ["ls"])
        reader.shells = [pane: "vim"]
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) == .unavailable(.notAShell) }
        cache.enterSent(pane, after: .milliseconds(10))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(reader.reads, [])
    }

    /// An open menu rebuilds in place when its pane's version goes up: when a read finds something new, and only
    /// then.
    func testTheVersionGoesUpOnlyWhenWhatThePaneShowsChanges() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.refresh(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["ls"]) }
        let first = cache.version(for: pane)
        XCTAssertGreaterThan(first, 0)

        cache.refresh(pane)
        try await reader.waitForReads(2)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cache.version(for: pane), first, "the same history leaves the open menu alone")

        reader.commands.append("make test")
        cache.refresh(pane)
        try await waitUntil { cache.state(for: self.pane) == self.loaded(["make test", "ls"]) }
        XCTAssertGreaterThan(cache.version(for: pane), first)
        XCTAssertEqual(cache.version(for: other), 0)
    }

    func testTheKeyShowsOnlyForAPaneWithCommands() async throws {
        let items = [
            InputSurfaceItem(id: "esc", label: "esc", symbol: nil, origin: .builtIn, action: .key(.escape)),
            InputSurfaceItem(id: "hist", label: "hist", symbol: nil, origin: .builtIn, action: .key(.history)),
            InputSurfaceItem(id: "tab", label: "tab", symbol: nil, origin: .builtIn, action: .key(.tab)),
        ]
        let reader = Reader(commands: [])
        reader.shells = [pane: "zsh", other: "vim"]
        let cache = reader.cache()
        func shown(_ pane: TmuxPaneID?) -> [String] { cache.shownItems(items, pane: pane).map(\.label) }

        XCTAssertEqual(shown(pane), ["esc", "tab"], "hidden while the first read is under way")
        XCTAssertEqual(shown(nil), ["esc", "tab"])
        cache.prefetch(pane)
        cache.prefetch(other)
        try await waitUntil { cache.state(for: self.pane) != .loading && cache.state(for: self.other) != .loading }
        XCTAssertEqual(shown(pane), ["esc", "tab"], "hidden with no history")
        XCTAssertEqual(shown(other), ["esc", "tab"], "hidden in a pane running a program")

        reader.commands = ["ls"]
        cache.refresh(pane)
        try await waitUntil { cache.showsKey(for: self.pane) }
        XCTAssertEqual(shown(pane), ["esc", "hist", "tab"])
        XCTAssertEqual(shown(other), ["esc", "tab"], "each pane its own")

        let fresh = reader.cache()
        reader.fails = true
        fresh.prefetch(pane)
        try await waitUntil { fresh.state(for: self.pane) == .unavailable(.failed) }
        XCTAssertFalse(fresh.showsKey(for: pane), "hidden when the history can't be read")
    }

    /// Once a pane has shown its commands, a read that fails keeps them, so the key doesn't flicker away.
    func testAFailedRefreshKeepsTheCommandsShown() async throws {
        let reader = Reader(commands: ["ls"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.showsKey(for: self.pane) }

        reader.fails = true
        cache.refresh(pane)
        try await reader.waitForReads(2)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cache.state(for: pane), loaded(["ls"]))
        XCTAssertTrue(cache.showsKey(for: pane))
    }

    /// Each read logs how long it took; never a command.
    func testEachReadLogsItsDurationAndNoCommands() async throws {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let reader = Reader(commands: ["echo secret-command"])
        let cache = reader.cache()
        cache.prefetch(pane)
        try await waitUntil { cache.showsKey(for: self.pane) }
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let cached = log.split(separator: "\n").filter { $0.contains("shellHistory.cached") }
        XCTAssertEqual(cached.count, 1, log)
        XCTAssertTrue(cached[0].contains(" ms="), String(cached[0]))
        XCTAssertFalse(log.contains("secret-command"))
    }
}
