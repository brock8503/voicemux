import XCTest
@testable import VoiceMux

/// The monitor reports each options read's outcome for Settings' warning line: a failure only while the
/// revision fetch works (a dead link isn't a config that can't be read), and any good read clears it.
@MainActor
final class TmuxConfigReadResultTests: XCTestCase {
    private struct Failure: Error {}

    @MainActor
    private final class Link {
        var failsRevision = false
        var failsRead = false
        var readError: any Error = Failure()
        var holdsReads = false
        var held: [CheckedContinuation<Void, Never>] = []
        var results: [Bool] = []

        func release() {
            holdsReads = false
            held.forEach { $0.resume() }
            held = []
        }

        func run(_ command: String) async throws -> String {
            if command == TmuxConfigMonitor.revisionCommand {
                if failsRevision { throw Failure() }
                return "a\n"
            }
            if command == TmuxConfigMonitor.readCommand {
                if holdsReads { await withCheckedContinuation { held.append($0) } }
                if failsRead { throw readError }
                return "@voicemux-font-size 12\n"
            }
            throw TmuxCommandError.commandFailed("unknown flag -B")
        }
    }

    private func makeMonitor(_ link: Link) -> TmuxConfigMonitor {
        let monitor = TmuxConfigMonitor(
            run: { try await link.run($0) }, clock: ManualClock(), pollInterval: .seconds(15),
            logger: TestLogSink().logger
        )
        monitor.onReadResult = { result in
            if case .success = result { link.results.append(true) } else { link.results.append(false) }
        }
        return monitor
    }

    private func waitForResults(_ link: Link, _ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<10_000 where link.results.count < count { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(link.results.count, count, file: file, line: line)
    }

    func testAFailedReadIsReportedAndTheNextGoodReadClearsIt() async {
        let link = Link()
        link.failsRead = true
        let monitor = makeMonitor(link)
        monitor.start()
        await waitForResults(link, 1)
        link.failsRead = false
        monitor.readAgain()
        await waitForResults(link, 2)
        XCTAssertEqual(link.results, [false, true])
        monitor.stop()
    }

    func testEveryFailedReadIsReportedNotOnlyTheFirst() async {
        let link = Link()
        link.failsRead = true
        let monitor = makeMonitor(link)
        monitor.start()
        await waitForResults(link, 1)
        monitor.readAgain()
        await waitForResults(link, 2)
        XCTAssertEqual(link.results, [false, false])
        monitor.stop()
    }

    func testALinkLostBetweenTheRevisionAndTheReadReportsNoFailure() async {
        for lost in [TmuxCommandError.connectionLost, .sessionUnavailable] {
            let link = Link()
            link.failsRead = true
            link.readError = lost
            let monitor = makeMonitor(link)
            monitor.start()
            try? await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(link.results, [], "\(lost) read as an unreadable config")
            monitor.stop()
        }
    }

    func testAReadDroppedByStopReportsNothing() async {
        let link = Link()
        link.failsRead = true
        link.holdsReads = true
        let monitor = makeMonitor(link)
        monitor.start()
        for _ in 0..<10_000 where link.held.isEmpty { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(link.held.count, 1, "the read never started")
        monitor.stop()
        link.release()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(link.results, [], "a dropped read reported")
    }

    func testADeadLinkReportsNoFailure() async {
        let link = Link()
        link.failsRevision = true
        link.failsRead = true
        let monitor = makeMonitor(link)
        monitor.start()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(link.results, [], "a link drop read as an unreadable config")
        monitor.stop()
    }

    func testSettingsLineSaysHowOldTheCopyIsAndClearsOnAGoodRead() {
        let reads = TmuxConfigReadState()
        let server = UUID()
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        reads.noteCopy(readAt: now.addingTimeInterval(-300), serverID: server)
        XCTAssertNil(reads.warning(serverID: server, now: now))

        reads.noteRead(.failure(Failure()), serverID: server)
        XCTAssertEqual(
            reads.warning(serverID: server, now: now),
            "Couldn’t read the server’s tmux config. Using the copy read 5m ago."
        )

        reads.noteRead(.success(()), serverID: server)
        XCTAssertNil(reads.warning(serverID: server, now: now))
    }

    func testWithNoCopyTimeTheLineSaysOnlyThatTheReadFailed() {
        let reads = TmuxConfigReadState()
        let server = UUID()
        reads.noteRead(.failure(Failure()), serverID: server)
        XCTAssertEqual(
            reads.warning(serverID: server), "Couldn’t read the server’s tmux config."
        )
        reads.forget(serverID: server)
        XCTAssertNil(reads.warning(serverID: server))
    }

    func testTheProblemsRowSaysItCountsTheEarlierCopyWhileAReadFails() {
        let fine = TerminalSettingsView.tmuxProblemsSummary(0, of: .current)
        XCTAssertEqual(fine.shown, "No problems")
        XCTAssertEqual(fine.spoken, "No problems")
        let earlier = TerminalSettingsView.tmuxProblemsSummary(0, of: .earlier)
        XCTAssertEqual(earlier.shown, "No problems (earlier copy)")
        XCTAssertEqual(earlier.spoken, "No problems in the earlier copy")
        let two = TerminalSettingsView.tmuxProblemsSummary(2, of: .earlier)
        XCTAssertEqual(two.shown, "2 (earlier copy)")
        XCTAssertEqual(two.spoken, "2 problems in the earlier copy")
    }

    func testAFailedReadWithNoCopyClaimsNoEarlierCopy() {
        let reads = TmuxConfigReadState()
        let server = UUID()
        XCTAssertEqual(reads.copy(serverID: server), .current)
        reads.noteRead(.failure(TmuxCommandError.commandFailed("refused")), serverID: server)
        XCTAssertEqual(reads.copy(serverID: server), .none)
        let row = TerminalSettingsView.tmuxProblemsSummary(0, of: reads.copy(serverID: server))
        XCTAssertEqual(row.shown, "Not read")
        XCTAssertEqual(row.spoken, "Not read yet")
        reads.noteCopy(readAt: Date(), serverID: server)
        XCTAssertEqual(reads.copy(serverID: server), .earlier)
        reads.noteRead(.success(()), serverID: server)
        XCTAssertEqual(reads.copy(serverID: server), .current)
    }
}
