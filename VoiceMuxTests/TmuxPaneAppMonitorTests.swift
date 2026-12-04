import XCTest
@testable import VoiceMux

@MainActor
final class TmuxPaneAppMonitorTests: XCTestCase {
    private struct Failure: Error {}

    @MainActor
    private final class Script {
        var acceptsSubscription = true
        /// What a refused subscribe throws: by default tmux's `%error` reply, as tmux 3.1 sends.
        var subscribeFailure: any Error = TmuxCommandError.commandFailed("unknown flag -B")
        var failsPolls = false
        var apps: [UInt64: String] = [3: " Claude \n"]
        private(set) var commands: [String] = []

        func run(_ command: String) async throws -> String {
            commands.append(command)
            if command.hasPrefix("refresh-client -B '\(TmuxPaneAppMonitor.subscriptionName):") {
                if !acceptsSubscription { throw subscribeFailure }
                return ""
            }
            if command.hasPrefix("display-message") {
                if failsPolls { throw Failure() }
                let id = UInt64(command.split(separator: "%")[1].prefix { $0.isNumber }) ?? 0
                return apps[id] ?? ""
            }
            return ""
        }

        var subscribes: [String] { commands.filter { $0.hasPrefix("refresh-client -B '\(TmuxPaneAppMonitor.subscriptionName):") } }
        var polls: [String] { commands.filter { $0.hasPrefix("display-message") } }
    }

    private final class Counter {
        var changes = 0
        var refusals = 0
        var subscribeFailures = 0
        var failures = 0
        var polled: [(TmuxPaneID, String)] = []
    }

    private func makeMonitor(_ script: Script, _ clock: ManualClock, _ counter: Counter) -> TmuxPaneAppMonitor {
        let monitor = TmuxPaneAppMonitor(
            run: { try await script.run($0) },
            clock: clock,
            pollInterval: .seconds(3),
            failures: RepeatedFailureFilter { _ in counter.failures += 1 },
            logRefusal: { _ in counter.refusals += 1 },
            logSubscribeFailure: { _ in counter.subscribeFailures += 1 }
        )
        monitor.onChange = { counter.changes += 1 }
        monitor.onFocusedApp = { counter.polled.append(($0, $1)) }
        monitor.focusedPaneID = { TmuxPaneID(rawValue: 3) }
        return monitor
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(30)) }

    /// A format that can't go into the one-line, tab-separated pane query falls back to the default.
    func testFormatFallsBackOnAQuoteOrAControlCharacter() {
        XCTAssertEqual(TmuxPaneAppMonitor.format("#{@pane_app}"), "#{@pane_app}")
        for unusable in ["#{@pane_app}'", "#{@pane_app}\n", "a\tb", "a\u{7F}"] {
            XCTAssertEqual(TmuxPaneAppMonitor.format(unusable), TmuxPaneAppMonitor.defaultFormat, unusable.debugDescription)
        }
        XCTAssertEqual(TmuxPaneAppMonitor.format(nil), TmuxPaneAppMonitor.defaultFormat)
    }

    func testSubscribesOnlyAfterAttachWithAProfile() async {
        let script = Script(), counter = Counter()
        let monitor = makeMonitor(script, ManualClock(), counter)
        monitor.wantsApps = true
        await settle()
        XCTAssertEqual(script.subscribes, [], "not attached yet")
        monitor.isAttached = true
        await settle()
        XCTAssertEqual(script.subscribes, ["refresh-client -B 'voicemux-app:%*:#{pane_current_command}'"])
        XCTAssertEqual(counter.changes, 1, "the apps are read once it is taken")
    }

    func testAppFormatGoesIntoTheSubscriptionAndResubscribesOnChange() async {
        let script = Script(), counter = Counter()
        let monitor = makeMonitor(script, ManualClock(), counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        monitor.appFormat = "#{@pane_app}"
        await settle()
        XCTAssertEqual(script.subscribes.last, "refresh-client -B 'voicemux-app:%*:#{@pane_app}'")
        monitor.appFormat = "#{?x,it's,y}"
        await settle()
        XCTAssertEqual(script.subscribes.last, "refresh-client -B 'voicemux-app:%*:#{pane_current_command}'")
    }

    func testNotificationTriggersReread() async {
        let script = Script(), counter = Counter()
        let monitor = makeMonitor(script, ManualClock(), counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        await settle()
        let before = counter.changes
        monitor.subscriptionChanged(name: "voicemux-app", value: "claude")
        monitor.subscriptionChanged(name: "voicemux-rev", value: "2")
        XCTAssertEqual(counter.changes, before + 1, "only its own subscription counts")
    }

    func testNoSubscribeAndNoPollWithoutProfiles() async {
        let script = Script(), counter = Counter()
        script.acceptsSubscription = false
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock, counter)
        monitor.isAttached = true
        monitor.isSelected = true
        await settle()
        clock.advance(by: .seconds(30))
        await settle()
        XCTAssertEqual(script.commands, [])
        XCTAssertEqual(clock.startedSleeps, 0)
    }

    func testTurningProfilesOffUnsubscribes() async {
        let script = Script(), counter = Counter()
        let monitor = makeMonitor(script, ManualClock(), counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        await settle()
        monitor.wantsApps = false
        await settle()
        XCTAssertEqual(script.commands.last, TmuxPaneAppMonitor.unsubscribeCommand)
    }

    func testRefusedSubscriptionLogsOnceAndPollsOnlyTheFocusedPane() async {
        let script = Script(), counter = Counter()
        script.acceptsSubscription = false
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock, counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        monitor.isSelected = true
        await settle()
        XCTAssertEqual(counter.refusals, 1)
        let asleep = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(asleep)
        clock.advance(by: .seconds(3))
        await settle()
        XCTAssertEqual(script.polls, ["display-message -p -t %3 '#{pane_current_command}'"])
        XCTAssertEqual(counter.polled.first?.0, TmuxPaneID(rawValue: 3))
        XCTAssertEqual(counter.polled.first?.1, "claude")
        monitor.isAttached = false
    }

    func testFallbackPollIsGated() async {
        for gate in ["unselected", "inactive"] {
            let script = Script(), counter = Counter()
            script.acceptsSubscription = false
            let clock = ManualClock()
            let monitor = makeMonitor(script, clock, counter)
            monitor.isAttached = true
            monitor.wantsApps = true
            monitor.isSelected = gate != "unselected"
            monitor.isAppActive = gate != "inactive"
            await settle()
            clock.advance(by: .seconds(30))
            await settle()
            XCTAssertEqual(script.polls, [], gate)
            XCTAssertEqual(clock.startedSleeps, 0, gate)
        }
    }

    func testPollStopsWhenTheAppGoesInactive() async {
        let script = Script(), counter = Counter()
        script.acceptsSubscription = false
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock, counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        monitor.isSelected = true
        await settle()
        let asleep = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(asleep)
        monitor.isAppActive = false
        await settle()
        XCTAssertEqual(clock.pendingSleepers, 0)
        monitor.isAttached = false
    }

    func testRepeatedPollFailuresLogOnceUntilRecovery() async {
        let script = Script(), counter = Counter()
        script.acceptsSubscription = false
        script.failsPolls = true
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock, counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        monitor.isSelected = true
        await settle()
        for round in 1...3 {
            let asleep = await clock.waitForPendingSleepers(1)
            XCTAssertTrue(asleep)
            clock.advance(by: .seconds(3))
            while script.polls.count < round { await settle() }
            await settle()
        }
        XCTAssertEqual(counter.failures, 1)
        script.failsPolls = false
        let asleep = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(asleep)
        clock.advance(by: .seconds(3))
        while counter.polled.isEmpty { await settle() }
        script.failsPolls = true
        let again = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(again)
        clock.advance(by: .seconds(3))
        while counter.failures < 2 { await settle() }
        XCTAssertEqual(counter.failures, 2, "a failure after a recovery logs again")
        monitor.isAttached = false
    }

    func testTmuxErrorReplyIsRefusalButTransportErrorIsNot() async {
        // tmux 3.1 answers with a `%error` block: a refusal, and the focused pane is polled instead.
        let refusing = Script(), refusedCounter = Counter()
        refusing.acceptsSubscription = false
        let refusedClock = ManualClock()
        let refused = makeMonitor(refusing, refusedClock, refusedCounter)
        refused.isAttached = true
        refused.wantsApps = true
        refused.isSelected = true
        await settle()
        XCTAssertEqual(refusedCounter.refusals, 1)
        XCTAssertEqual(refusedCounter.subscribeFailures, 0)
        let polling = await refusedClock.waitForPendingSleepers(1)
        XCTAssertTrue(polling, "a refusal falls back to the poll")
        refused.isAttached = false

        // A failure that isn't tmux refusing is logged as one, and this attach polls too; the next attach
        // subscribes again.
        let dropping = Script(), droppedCounter = Counter()
        dropping.acceptsSubscription = false
        dropping.subscribeFailure = TmuxCommandError.connectionLost
        let droppedClock = ManualClock()
        let dropped = makeMonitor(dropping, droppedClock, droppedCounter)
        dropped.isAttached = true
        dropped.wantsApps = true
        dropped.isSelected = true
        await settle()
        XCTAssertEqual(droppedCounter.refusals, 0)
        XCTAssertEqual(droppedCounter.subscribeFailures, 1)
        dropped.isAttached = false
        dropping.acceptsSubscription = true
        dropped.isAttached = true
        await settle()
        XCTAssertEqual(dropping.subscribes.count, 2, "a failed subscribe isn't a refusal; the next attach subscribes")
        dropped.isAttached = false

        // A cancelled subscribe is neither.
        let cancelling = Script(), cancelledCounter = Counter()
        cancelling.acceptsSubscription = false
        cancelling.subscribeFailure = CancellationError()
        let cancelled = makeMonitor(cancelling, ManualClock(), cancelledCounter)
        cancelled.isAttached = true
        cancelled.wantsApps = true
        await settle()
        XCTAssertEqual(cancelledCounter.refusals, 0)
        XCTAssertEqual(cancelledCounter.subscribeFailures, 0)
        cancelled.isAttached = false
    }

    func testFailedSubscribeFallsBackToPollingTheFocusedPane() async {
        let script = Script(), counter = Counter()
        script.acceptsSubscription = false
        script.subscribeFailure = TmuxCommandError.commandUnanswered("tmux skipped the command.")
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock, counter)
        monitor.isAttached = true
        monitor.wantsApps = true
        monitor.isSelected = true
        await settle()
        XCTAssertEqual(counter.subscribeFailures, 1)
        let asleep = await clock.waitForPendingSleepers(1)
        XCTAssertTrue(asleep, "a failed subscribe falls back to the poll")
        clock.advance(by: .seconds(3))
        for _ in 0..<100 where counter.polled.isEmpty { await settle() }
        XCTAssertEqual(counter.polled.first?.0, TmuxPaneID(rawValue: 3))
        XCTAssertEqual(counter.polled.first?.1, "claude", "the pane app still updates")
        XCTAssertEqual(script.subscribes.count, 1, "the poll doesn't ask for the subscription again")
        monitor.isAttached = false
    }

    func testRouterSendsEachSubscriptionToItsOwner() {
        let router = TmuxSubscriptionRouter()
        var rev: [String] = [], app: [String] = []
        router.register("voicemux-rev") { rev.append($0) }
        router.register("voicemux-app") { app.append($0) }
        router.route(name: "voicemux-rev", value: "7")
        router.route(name: "voicemux-app", value: "claude")
        router.route(name: "other", value: "x")
        XCTAssertEqual(rev, ["7"])
        XCTAssertEqual(app, ["claude"])
    }

    func testRepeatedFailuresLogOnce() {
        var logged = 0
        let filter = RepeatedFailureFilter { _ in logged += 1 }
        filter.failed(Failure())
        filter.failed(Failure())
        XCTAssertEqual(logged, 1)
        filter.recovered()
        filter.failed(Failure())
        XCTAssertEqual(logged, 2)
    }
}
