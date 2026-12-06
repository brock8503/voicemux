import XCTest

@testable import VoiceMux

/// The cache keeps nothing for a pane that has gone, nor for a restarted server's panes: tmux numbers a new server's
/// panes from %0 again, and its %0 is not the old one.
@MainActor
final class ShellHistoryCachePruningTests: XCTestCase {
    private let pane: TmuxPaneID = 0
    private let other: TmuxPaneID = 1
    private let serverA = TmuxServerIdentity(serverPID: 100, sessionID: 0, sessionCreated: 1_700_000_000)
    private let serverB = TmuxServerIdentity(serverPID: 200, sessionID: 0, sessionCreated: 1_700_000_500)

    private func cache(reads: @escaping () -> Void = {}, delay: Duration? = nil) -> ShellHistoryCache {
        ShellHistoryCache(
            limit: 50,
            paneCurrentCommand: { _ in "zsh" },
            read: { shell, _ in
                reads()
                if let delay { try await Task.sleep(for: delay) }
                return ShellHistory(shell: shell, entries: ["ls"])
            }
        )
    }

    private func load(_ cache: ShellHistoryCache, _ pane: TmuxPaneID) async throws {
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: pane) != .loading }
    }

    func testAPaneThatLeavesTheLayoutIsDropped() async throws {
        let cache = cache()
        try await load(cache, pane)
        try await load(cache, other)
        cache.historyBumped(other, value: "1-1")
        cache.enterSent(other, after: .seconds(60))
        XCTAssertEqual(cache.knownPanes, [pane, other])

        cache.keepPanes([pane])

        XCTAssertEqual(cache.knownPanes, [pane], "nothing kept for the closed pane, its Enter re-read included")
        XCTAssertFalse(cache.hasHook(other))
        XCTAssertEqual(cache.state(for: other), .loading)
        XCTAssertEqual(cache.version(for: other), 0)
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["ls"])))
    }

    /// A topology with no panes, as one can be while the session attaches, isn't the panes closing.
    func testAnEmptyLayoutDropsNothing() async throws {
        let cache = cache()
        try await load(cache, pane)
        cache.keepPanes([])
        XCTAssertEqual(cache.knownPanes, [pane])
    }

    /// After a tmux restart the new %0 has no hook until its own shell bumps it: the old %0's, and its 300 s timer,
    /// are gone with the old server.
    func testARestartedServersPanesStartOver() async throws {
        let cache = cache()
        cache.attached(to: serverA)
        try await load(cache, pane)
        cache.historyBumped(pane, value: "1-1")
        try await waitUntil { cache.hasHook(self.pane) }
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.hookedFreshFor))

        cache.attached(to: serverA)
        XCTAssertTrue(cache.hasHook(pane), "a reconnect to the same server keeps it all")

        cache.attached(to: serverB)
        XCTAssertFalse(cache.hasHook(pane))
        XCTAssertEqual(cache.state(for: pane), .loading)
        XCTAssertEqual(cache.knownPanes, [])

        try await load(cache, pane)
        XCTAssertEqual(cache.nextPrefetch(pane), .seconds(ShellHistoryCache.freshFor))
    }

    /// A server that can't say which it is changes nothing.
    func testAnUnknownServerKeepsWhatWasRead() async throws {
        let cache = cache()
        cache.attached(to: serverA)
        try await load(cache, pane)
        cache.attached(to: nil)
        cache.attached(to: serverA)
        XCTAssertEqual(cache.knownPanes, [pane])
    }

    /// A read under way for a pane that closes keeps nothing when it ends.
    func testAReadOfAPaneThatClosesKeepsNothing() async throws {
        var reads = 0
        let cache = cache(reads: { reads += 1 }, delay: .milliseconds(100))
        cache.refresh(pane)
        try await waitUntil { reads == 1 }

        cache.keepPanes([other])
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(cache.knownPanes, [], "the read that ended after the pane closed kept nothing")
        XCTAssertEqual(cache.state(for: pane), .loading)
        cache.refresh(pane)
        try await waitUntil { reads == 2 }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
