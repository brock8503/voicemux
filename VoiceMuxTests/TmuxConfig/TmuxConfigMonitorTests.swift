import XCTest
@testable import VoiceMux

@MainActor
final class TmuxConfigMonitorTests: XCTestCase {
    private let interval = Duration.seconds(15)

    /// Answers the revision command from a script (the last entry repeats) and the read command with one option.
    @MainActor
    private final class Script {
        var revisions: [String]
        var failReads = 0
        var failRevisions = 0
        /// Takes `refresh-client -B` as tmux 3.2 does; by default it refuses it, as tmux 3.1 does.
        var acceptsSubscription = false
        /// What a refused subscribe throws: by default tmux's `%error` reply, as tmux 3.1 sends.
        var subscribeFailure: any Error = TmuxCommandError.commandFailed("unknown flag -B")
        /// Holds each options read until `releaseReads`.
        var holdsReads = false
        private var heldReads: [CheckedContinuation<Void, Never>] = []
        private(set) var subscribeCalls = 0
        private(set) var unsubscribeCalls = 0
        private(set) var revisionCalls = 0
        private(set) var readCalls = 0
        private(set) var options: [[String: String]] = []

        init(revisions: [String]) { self.revisions = revisions }

        struct Failure: Error {}

        func record(_ value: [String: String]) { options.append(value) }

        var heldReadCount: Int { heldReads.count }

        func releaseReads() {
            holdsReads = false
            let held = heldReads
            heldReads = []
            held.forEach { $0.resume() }
        }

        func run(_ command: String) async throws -> String {
            if command == TmuxConfigMonitor.revisionCommand {
                revisionCalls += 1
                if failRevisions > 0 { failRevisions -= 1; throw Failure() }
                let index = min(revisionCalls - 1, revisions.count - 1)
                return revisions[index] + "\n"
            }
            if command == TmuxConfigMonitor.unsubscribeCommand {
                unsubscribeCalls += 1
                return ""
            }
            if command == TmuxConfigMonitor.subscribeCommand {
                subscribeCalls += 1
                if !acceptsSubscription { throw subscribeFailure }
                return ""
            }
            XCTAssertEqual(command, TmuxConfigMonitor.readCommand)
            readCalls += 1
            if holdsReads { await withCheckedContinuation { heldReads.append($0) } }
            if failReads > 0 { failReads -= 1; throw Failure() }
            return "@voicemux-font-size \(readCalls)\n"
        }
    }

    private func makeMonitor(_ script: Script, clock: ManualClock, log: TestLogSink = TestLogSink()) -> TmuxConfigMonitor {
        let monitor = TmuxConfigMonitor(
            run: { try await script.run($0) },
            clock: clock,
            pollInterval: interval,
            logger: log.logger
        )
        monitor.onOptions = { script.record($0) }
        return monitor
    }

    /// Waits until the monitor's timer is asleep on the clock, which means any read before it has finished.
    private func waitForTimer(_ clock: ManualClock, file: StaticString = #filePath, line: UInt = #line) async {
        let asleep = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(asleep, "the poll timer never started waiting", file: file, line: line)
    }

    /// Waits until no timer is waiting, so nothing will poll however far the clock moves.
    private func waitForNoTimer(_ clock: ManualClock, file: StaticString = #filePath, line: UInt = #line) async {
        let none = await clock.waitForPendingSleepers(0)
        XCTAssertTrue(none, "a poll timer is still waiting", file: file, line: line)
    }

    private func waitForOptions(_ script: Script, _ count: Int, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<10_000 where script.options.count < count { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertEqual(script.options.count, count, file: file, line: line)
    }

    /// Moves the clock one interval once the timer waits, and returns when the poll it caused is done
    /// (the timer waits again).
    private func tick(_ clock: ManualClock, file: StaticString = #filePath, line: UInt = #line) async {
        await waitForTimer(clock, file: file, line: line)
        let started = clock.startedSleeps
        clock.advance(by: interval)
        for _ in 0..<10_000 where clock.startedSleeps == started { try? await Task.sleep(for: .milliseconds(1)) }
        await waitForTimer(clock, file: file, line: line)
    }

    func testReadsOnStart() async {
        let script = Script(revisions: ["a"])
        let monitor = makeMonitor(script, clock: ManualClock())
        monitor.start()
        await waitForOptions(script, 1)
        XCTAssertEqual(script.options.first, ["@voicemux-font-size": "1"])
        monitor.stop()
    }

    func testPollRereadsOnlyWhenRevisionChanges() async {
        let script = Script(revisions: ["a", "a", "a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 1)
        await tick(clock)
        await tick(clock)
        XCTAssertEqual(script.revisionCalls, 3)
        XCTAssertEqual(script.readCalls, 1)
        await tick(clock)
        XCTAssertEqual(script.revisionCalls, 4)
        XCTAssertEqual(script.readCalls, 2)
        monitor.stop()
    }

    func testEmptyRevisionNeverLoops() async {
        let script = Script(revisions: [""])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        for _ in 0..<5 { await tick(clock) }
        XCTAssertEqual(script.revisionCalls, 6)
        XCTAssertEqual(script.readCalls, 1)
        monitor.stop()
    }

    func testFailedReadKeepsPolling() async {
        let script = Script(revisions: ["a", "b"])
        script.failReads = 1
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 1)
        XCTAssertTrue(script.options.isEmpty)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 2)
        XCTAssertEqual(script.options.count, 1)
        monitor.stop()
    }

    func testFailedRevisionSkipsTheReadAndKeepsPolling() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        script.failRevisions = 1
        await tick(clock)
        XCTAssertEqual(script.revisionCalls, 2)
        XCTAssertEqual(script.readCalls, 1)
        await tick(clock)
        XCTAssertEqual(script.revisionCalls, 3)
        XCTAssertEqual(script.readCalls, 1)
        monitor.stop()
    }

    func testNoPollingInBackground() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        monitor.appDidEnterBackground()
        await waitForNoTimer(clock)
        clock.advance(by: interval * 3)
        await Task.yield()
        XCTAssertEqual(script.revisionCalls, 1)
        XCTAssertEqual(script.readCalls, 1)
        monitor.stop()
    }

    func testForegroundRereads() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        monitor.appDidEnterBackground()
        await waitForNoTimer(clock)
        monitor.appDidBecomeActive()
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 2)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 2)
        monitor.stop()
    }

    /// A server's tmux config switched back on is read at once, though its revision hasn't changed.
    func testReadAgainReadsAtOnceAndKeepsPolling() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 1)

        monitor.readAgain()
        await waitForOptions(script, 2)
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 2)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 2, "the same revision isn't read again")

        // A stopped monitor reads nothing.
        monitor.stop()
        monitor.readAgain()
        await Task.yield()
        XCTAssertEqual(script.readCalls, 2)
    }

    func testStartWhileInactiveReadsOnceAndDoesNotPoll() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.appDidEnterBackground()
        monitor.start()
        await waitForOptions(script, 1)
        XCTAssertEqual(clock.pendingSleepers, 0)
        clock.advance(by: interval * 3)
        await Task.yield()
        XCTAssertEqual(script.readCalls, 1)
        XCTAssertEqual(script.revisionCalls, 1)
        monitor.appDidBecomeActive()
        await waitForTimer(clock)
        XCTAssertEqual(script.readCalls, 2)
        await tick(clock)
        XCTAssertEqual(script.revisionCalls, 3)
        monitor.stop()
    }

    func testStopCancels() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForTimer(clock)
        monitor.stop()
        await waitForNoTimer(clock)
        clock.advance(by: interval * 3)
        monitor.appDidBecomeActive()
        await Task.yield()
        XCTAssertEqual(clock.pendingSleepers, 0)
        XCTAssertEqual(script.revisionCalls, 1)
        XCTAssertEqual(script.readCalls, 1)
    }

    func testDeallocatedMonitorStopsPolling() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        var monitor: TmuxConfigMonitor? = makeMonitor(script, clock: clock)
        monitor?.start()
        await waitForTimer(clock)
        monitor = nil
        await waitForNoTimer(clock)
        clock.advance(by: interval * 3)
        await Task.yield()
        XCTAssertEqual(script.revisionCalls, 1)
    }

    // MARK: Subscription

    private func waitFor(_ condition: () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<10_000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func testSubscriptionSuccessStopsPolling() async {
        let script = Script(revisions: ["a", "b"])
        script.acceptsSubscription = true
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForOptions(script, 1)
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never subscribed")
        await waitForNoTimer(clock)
        clock.advance(by: interval * 3)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(script.options.count, 1, "a subscribed monitor doesn't poll")
        monitor.stop()
    }

    func testSubscriptionErrorKeepsPolling() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForOptions(script, 1)
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never tried to subscribe")
        await tick(clock)
        await waitForOptions(script, 2)
        XCTAssertEqual(script.subscribeCalls, 1, "a refused subscription isn't asked again on every poll")
        monitor.stop()
    }

    func testFailedSubscribeKeepsPolling() async {
        let script = Script(revisions: ["a", "b"])
        script.subscribeFailure = TmuxCommandError.connectionLost
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForOptions(script, 1)
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never tried to subscribe")
        await tick(clock)
        await waitForOptions(script, 2)
        monitor.stop()
    }

    func testNotificationRereads() async {
        let script = Script(revisions: ["a"])
        script.acceptsSubscription = true
        let monitor = makeMonitor(script, clock: ManualClock())
        monitor.start()
        await waitForOptions(script, 1)
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never subscribed")

        monitor.subscriptionChanged(name: "voicemux-rev", value: "a")
        monitor.subscriptionChanged(name: "something-else", value: "z")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(script.options.count, 1, "an unchanged revision or another subscription reads nothing")

        script.revisions = ["b"]
        monitor.subscriptionChanged(name: "voicemux-rev", value: "b")
        await waitForOptions(script, 2)
        monitor.stop()
    }

    func testNotificationDuringReadCoalesces() async {
        let script = Script(revisions: ["a"])
        script.acceptsSubscription = true
        script.holdsReads = true
        let monitor = makeMonitor(script, clock: ManualClock())
        monitor.start()
        await waitFor({ script.heldReadCount == 1 }, "the first read never started")

        monitor.subscriptionChanged(name: "voicemux-rev", value: "b")
        monitor.subscriptionChanged(name: "voicemux-rev", value: "c")
        script.releaseReads()

        await waitForOptions(script, 2)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(script.options.count, 2, "changes during a read make exactly one more read")
        XCTAssertEqual(script.readCalls, 2)
        monitor.stop()
    }

    func testResubscribesAfterRestart() async {
        let script = Script(revisions: ["a"])
        script.acceptsSubscription = true
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never subscribed")
        monitor.stop()

        monitor.start()
        await waitForOptions(script, 2)
        await waitFor({ script.subscribeCalls == 2 }, "a new attach didn't subscribe again")
        await waitForNoTimer(clock)
        monitor.stop()
    }

    /// Turned off, as when the server's tmux config is switched off, the monitor drops its subscription and
    /// reads nothing more.
    func testTurnOffUnsubscribesAndStopsReading() async {
        let script = Script(revisions: ["a", "b"])
        script.acceptsSubscription = true
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitFor({ script.subscribeCalls == 1 }, "the monitor never subscribed")
        await waitForOptions(script, 1)

        monitor.turnOff()
        await waitFor({ script.unsubscribeCalls == 1 }, "the monitor didn't unsubscribe")
        monitor.subscriptionChanged(name: TmuxConfigMonitor.subscriptionName, value: "b")
        await waitForNoTimer(clock)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(script.readCalls, 1, "a monitor turned off read again")
    }

    /// A monitor that never subscribed (tmux 3.1) has nothing to drop: it just stops polling.
    func testTurnOffWithoutASubscriptionSendsNothing() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await waitForOptions(script, 1)
        await waitForTimer(clock)

        monitor.turnOff()
        await waitForNoTimer(clock)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(script.unsubscribeCalls, 0)
    }

    func testUnsubscribeCommandNamesTheSubscription() {
        XCTAssertEqual(TmuxConfigMonitor.unsubscribeCommand, "refresh-client -B 'voicemux-rev'")
    }

    // MARK: Logging

    func testSubscriptionChangeLogsChangeSeen() async {
        let script = Script(revisions: ["a"])
        script.acceptsSubscription = true
        let log = TestLogSink()
        let monitor = makeMonitor(script, clock: ManualClock(), log: log)
        monitor.start()
        await waitForOptions(script, 1)
        await waitFor({ log.contains("info", "tmux", "tmuxConfig.subscribed") }, "the subscription was never logged")
        XCTAssertEqual(log.lines("tmuxConfig.changeSeen").count, 1)
        XCTAssertTrue(log.contains("info", "settings", "tmuxConfig.changeSeen"))
        XCTAssertTrue(log.lines("tmuxConfig.changeSeen")[0].hasSuffix(" revision=a previous=none via=start"))

        script.revisions = ["b"]
        monitor.subscriptionChanged(name: "voicemux-rev", value: "b")
        await waitForOptions(script, 2)
        let seen = log.lines("tmuxConfig.changeSeen")
        XCTAssertEqual(seen.count, 2)
        XCTAssertTrue(seen.last?.hasSuffix(" revision=b previous=a via=subscription") == true, "\(seen)")
        XCTAssertFalse(log.lines.contains { $0.contains("@voicemux-font-size") }, "option values stay out of the log")
        monitor.stop()
    }

    func testPollLogsChangeSeen() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let log = TestLogSink()
        let monitor = makeMonitor(script, clock: clock, log: log)
        monitor.start()
        await waitForTimer(clock)
        await tick(clock)
        XCTAssertTrue(log.lines("tmuxConfig.changeSeen").last?.hasSuffix(" revision=b previous=a via=poll") == true)
        await tick(clock)
        XCTAssertEqual(log.lines("tmuxConfig.changeSeen").count, 2, "an unchanged revision logs nothing")
        monitor.stop()
    }

    func testFailedReadLogsReloadFailed() async {
        let script = Script(revisions: ["a"])
        script.failReads = 1
        let clock = ManualClock()
        let log = TestLogSink()
        let monitor = makeMonitor(script, clock: clock, log: log)
        monitor.start()
        await waitForTimer(clock)
        await waitFor({ !log.lines("tmuxConfig.reloadFailed").isEmpty }, "the failed read was never logged")
        let failed = log.lines("tmuxConfig.reloadFailed")
        XCTAssertEqual(failed.count, 1)
        XCTAssertTrue(log.contains("error", "settings", "tmuxConfig.reloadFailed"))
        XCTAssertTrue(failed[0].contains("error_type=Failure"), failed[0])
        monitor.stop()
    }

    func testRepeatedReadFailuresLogOnceAndTheRevisionIsSeenOnce() async {
        let script = Script(revisions: ["a"])
        script.failReads = 3
        let clock = ManualClock()
        let log = TestLogSink()
        let monitor = makeMonitor(script, clock: clock, log: log)
        monitor.start()
        await waitForTimer(clock)
        await tick(clock)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 3, "each poll reads again while the read keeps failing")
        XCTAssertEqual(log.lines("tmuxConfig.reloadFailed").count, 1, "a failing read logs once, not per poll")
        XCTAssertEqual(log.lines("tmuxConfig.changeSeen").count, 1, "a revision whose read failed is seen once")
        XCTAssertTrue(log.lines("tmuxConfig.reloadRecovered").isEmpty)

        await tick(clock)
        XCTAssertEqual(script.options.count, 1)
        XCTAssertEqual(log.lines("tmuxConfig.reloadRecovered").count, 1)
        XCTAssertTrue(log.contains("info", "settings", "tmuxConfig.reloadRecovered"))
        XCTAssertEqual(log.lines("tmuxConfig.changeSeen").count, 1)
        monitor.stop()
    }

    func testRepeatedRevisionFailuresLogOnce() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let log = TestLogSink()
        let monitor = makeMonitor(script, clock: clock, log: log)
        monitor.start()
        await waitForTimer(clock)
        script.failRevisions = 3
        await tick(clock)
        await tick(clock)
        await tick(clock)
        XCTAssertEqual(log.lines("tmuxConfig.revisionFailed").count, 1, "a dead connection logs once, not per poll")
        XCTAssertTrue(log.contains("warning", "settings", "tmuxConfig.revisionFailed"))
        XCTAssertTrue(log.lines("tmuxConfig.revisionRecovered").isEmpty)

        await tick(clock)
        XCTAssertEqual(log.lines("tmuxConfig.revisionRecovered").count, 1)
        XCTAssertTrue(log.contains("info", "settings", "tmuxConfig.revisionRecovered"))

        script.failRevisions = 1
        await tick(clock)
        XCTAssertEqual(log.lines("tmuxConfig.revisionFailed").count, 2, "a failure after a recovery logs again")
        monitor.stop()
    }

    func testTmuxErrorReplyIsRefusalButTransportErrorIsNot() async {
        // tmux 3.1 answers `refresh-client -B` with a `%error` block: polling stays for this attach.
        let refusing = Script(revisions: ["a"])
        let refusedLog = TestLogSink()
        let refused = makeMonitor(refusing, clock: ManualClock(), log: refusedLog)
        refused.start()
        await waitFor({ refusing.subscribeCalls == 1 }, "the monitor never tried to subscribe")
        await waitFor({ !refusedLog.lines("tmuxConfig.subscriptionRefused").isEmpty }, "the refusal was never logged")
        XCTAssertTrue(refusedLog.contains("info", "tmux", "tmuxConfig.subscriptionRefused"))
        XCTAssertTrue(refusedLog.lines("tmuxConfig.subscriptionRefused")[0].contains(" fallback=poll"))
        XCTAssertTrue(refusedLog.lines("tmuxConfig.subscribeFailed").isEmpty)
        refused.appDidBecomeActive()
        await waitForOptions(refusing, 2)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(refusing.subscribeCalls, 1, "a refusal holds for the attach")
        refused.stop()

        // A lost connection is not tmux refusing: it is logged as an error and tried again.
        let dropping = Script(revisions: ["a"])
        dropping.subscribeFailure = TmuxCommandError.connectionLost
        let droppedLog = TestLogSink()
        let dropped = makeMonitor(dropping, clock: ManualClock(), log: droppedLog)
        dropped.start()
        await waitFor({ !droppedLog.lines("tmuxConfig.subscribeFailed").isEmpty }, "the failure was never logged")
        XCTAssertTrue(droppedLog.contains("error", "tmux", "tmuxConfig.subscribeFailed"))
        XCTAssertTrue(droppedLog.lines("tmuxConfig.subscribeFailed")[0].contains("error_type=TmuxCommandError"))
        XCTAssertTrue(droppedLog.lines("tmuxConfig.subscriptionRefused").isEmpty)
        dropped.appDidBecomeActive()
        await waitFor({ dropping.subscribeCalls == 2 }, "a failed subscribe isn't a refusal; it is tried again")
        dropped.stop()

        // A cancelled subscribe is neither.
        let cancelling = Script(revisions: ["a"])
        cancelling.subscribeFailure = CancellationError()
        let cancelledLog = TestLogSink()
        let cancelled = makeMonitor(cancelling, clock: ManualClock(), log: cancelledLog)
        cancelled.start()
        await waitFor({ cancelling.subscribeCalls == 1 }, "the monitor never tried to subscribe")
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(cancelledLog.lines("tmuxConfig.subscribeFailed").isEmpty)
        XCTAssertTrue(cancelledLog.lines("tmuxConfig.subscriptionRefused").isEmpty)
        cancelled.stop()
    }

    func testSubscribeCommandNamesTheRevision() {
        XCTAssertEqual(TmuxConfigMonitor.subscribeCommand, "refresh-client -B 'voicemux-rev::#{@voicemux-rev}'")
    }
}
