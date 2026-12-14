import XCTest

@testable import VoiceMux

/// A pane switched to starts the toolbar's `follow` again. If what was read for the pane is stale, the re-read waits a
/// moment, so its SSH exec doesn't share the link with the switch's recapture. A pane with nothing read yet is read at
/// once.
@MainActor
final class ShellHistoryCacheFollowStartTests: XCTestCase {
    private let pane: TmuxPaneID = 1

    func testAStaleHistoryIsReadAgainOnlyAfterTheStartDelay() async throws {
        let reader = FollowReader()
        var now = Date(timeIntervalSince1970: 0)
        let cache = reader.cache(now: { now })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        now += ShellHistoryCache.freshFor + 1

        let follow = Task { await cache.follow(self.pane, startDelay: .milliseconds(400)) }
        defer { follow.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(reader.reads, 1, "the stale history isn't read again during the switch")
        XCTAssertEqual(cache.state(for: pane), .loaded(ShellHistory(shell: .zsh, entries: ["ls"])), "it still shows")
        try await waitUntil { reader.reads == 2 }
    }

    func testAPaneWithNothingReadIsReadAtOnce() async throws {
        let reader = FollowReader()
        let cache = reader.cache()

        let follow = Task { await cache.follow(self.pane, startDelay: .seconds(10)) }
        defer { follow.cancel() }
        try await waitUntil { reader.reads == 1 }
    }

    func testFollowCancelledDuringTheWaitReadsNothing() async throws {
        let reader = FollowReader()
        var now = Date(timeIntervalSince1970: 0)
        let cache = reader.cache(now: { now })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        now += ShellHistoryCache.freshFor + 1

        let follow = Task { await cache.follow(self.pane, startDelay: .milliseconds(200)) }
        try await Task.sleep(for: .milliseconds(50))
        follow.cancel()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(reader.reads, 1, "a pane switched away from during the wait isn't read")
    }

    /// The other asks keep their own timing: a session shown again still reads its stale pane at once.
    func testShownStillReadsAtOnce() async throws {
        let reader = FollowReader()
        var now = Date(timeIntervalSince1970: 0)
        let cache = reader.cache(now: { now })
        cache.prefetch(pane)
        try await waitUntil { cache.state(for: self.pane) != .loading }
        now += ShellHistoryCache.freshFor + 1

        cache.shown(pane)
        try await waitUntil { reader.reads == 2 }
    }

    @MainActor private final class FollowReader {
        private(set) var reads = 0

        func cache(now: @escaping () -> Date = Date.init) -> ShellHistoryCache {
            ShellHistoryCache(
                limit: 50,
                now: now,
                paneCurrentCommand: { _ in "zsh" },
                read: { [unowned self] shell, _ in
                    self.reads += 1
                    return ShellHistory(shell: shell, entries: ["ls"])
                }
            )
        }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition())
    }
}
