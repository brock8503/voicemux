import XCTest

@testable import VoiceMux

/// How the adapter rereads the panes' titles: refreshes asked for while one is in flight make one more after it,
/// and a failed read keeps what the last one found. Pins them ahead of breaking up `refreshPaneTitles`.
@MainActor
final class TmuxPaneTitlesRefreshTests: XCTestCase {
    func testRefreshesDuringOneInFlightMakeOneMoreAfterIt() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        let replies = HeldReplies()
        adapter.paneTitlesQuery = { _ in try await replies.next() }

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(1)
        adapter.refreshPaneTitles()
        adapter.refreshPaneTitles()
        XCTAssertEqual(replies.asks, 1, "a refresh in flight holds the others back")

        replies.answer(.success("%0 1 0\t\tsh\tfirst\n"))
        try await replies.waitForAsks(2)
        XCTAssertEqual(adapter.paneTitles, [TmuxPaneID(rawValue: 0): "first"])
        replies.answer(.success("%0 1 0\t1\tvim\tsecond\n"))
        let settled = await waitUntil { adapter.paneTitles[TmuxPaneID(rawValue: 0)] == "second" }
        XCTAssertTrue(settled)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(replies.asks, 2, "the held-back refreshes make one more, not one each")
        XCTAssertEqual(adapter.paneApps, [TmuxPaneID(rawValue: 0): "vim"])
        XCTAssertEqual(adapter.paneIndexes, [TmuxPaneID(rawValue: 0): TmuxPaneIndex(window: 1, pane: 0)])
        XCTAssertEqual(adapter.paneAgentStates, [TmuxPaneID(rawValue: 0): .working])
    }

    func testAFailedReadKeepsWhatTheLastOneFound() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        let replies = HeldReplies()
        adapter.paneTitlesQuery = { _ in try await replies.next() }

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(1)
        replies.answer(.success("%0\t\tsh\tkept\n"))
        let first = await waitUntil { adapter.paneTitles[TmuxPaneID(rawValue: 0)] == "kept" }
        XCTAssertTrue(first)

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(2)
        replies.answer(.failure(TmuxCommandError.sessionUnavailable))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(adapter.paneTitles, [TmuxPaneID(rawValue: 0): "kept"])

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(3)
        replies.answer(.success("%0\t\tsh\tnext\n"))
        let next = await waitUntil { adapter.paneTitles[TmuxPaneID(rawValue: 0)] == "next" }
        XCTAssertTrue(next, "a failed read doesn't stop the next one")
    }

    /// The location bar waits for the panes' names: known once a read answers, not when one fails.
    func testThePanesNamesAreKnownOnceAReadAnswers() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        let replies = HeldReplies()
        adapter.paneTitlesQuery = { _ in try await replies.next() }
        XCTAssertFalse(adapter.hasPaneNames)

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(1)
        replies.answer(.failure(TmuxCommandError.sessionUnavailable))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(adapter.hasPaneNames, "a failed read named nothing")

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(2)
        replies.answer(.success(""))
        let known = await waitUntil { adapter.hasPaneNames }
        XCTAssertTrue(known, "a read that answers, even with no titles, says what the names are")
    }

    /// A first read that fails says the names won't come from it, so the location bar stops waiting for them
    /// rather than keep a reconnect's carried location up to its safety cap; a read that answers later clears it.
    func testAFailedFirstReadSaysTheNamesAreUnavailable() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        let replies = HeldReplies()
        adapter.paneTitlesQuery = { _ in try await replies.next() }
        XCTAssertFalse(adapter.paneNamesReadFailed)

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(1)
        replies.answer(.failure(TmuxCommandError.sessionUnavailable))
        let failed = await waitUntil { adapter.paneNamesReadFailed }
        XCTAssertTrue(failed, "a failed first read leaves the names unavailable")
        XCTAssertFalse(adapter.hasPaneNames)

        adapter.refreshPaneTitles()
        try await replies.waitForAsks(2)
        replies.answer(.success(""))
        let known = await waitUntil { adapter.hasPaneNames }
        XCTAssertTrue(known)
        XCTAssertFalse(adapter.paneNamesReadFailed, "names that came after all are no longer unavailable")
    }

    func testAFirstReadThatChangesNothingElseStillTellsTheViewOnce() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.paneTitlesQuery = { _ in "" }
        var sends = 0
        let observation = adapter.objectWillChange.sink { sends += 1 }
        adapter.refreshPaneTitles()
        let known = await waitUntil { adapter.hasPaneNames }
        XCTAssertTrue(known)
        XCTAssertEqual(sends, 1, "the names being known is the only change")

        adapter.refreshPaneTitles()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sends, 1, "a later read that changes nothing sends nothing")
        observation.cancel()
    }

    func testWithNothingToAskNothingIsAsked() async throws {
        let adapter = TmuxTerminalScreenAdapter()
        adapter.refreshPaneTitles()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(adapter.paneTitles, [:])
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}

/// Replies to the titles query, held until the test answers each.
@MainActor
private final class HeldReplies {
    private(set) var asks = 0
    private var waiting: [CheckedContinuation<String, any Error>] = []

    func next() async throws -> String {
        asks += 1
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    func answer(_ reply: Result<String, any Error>) {
        guard !waiting.isEmpty else { return XCTFail("no query is waiting") }
        waiting.removeFirst().resume(with: reply)
    }

    func waitForAsks(_ count: Int) async throws {
        let deadline = Date().addingTimeInterval(2)
        while asks < count || waiting.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(asks, count)
    }
}
