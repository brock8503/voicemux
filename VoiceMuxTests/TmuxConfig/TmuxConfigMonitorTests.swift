import XCTest
@testable import VoiceMux

@MainActor
final class TmuxConfigMonitorTests: XCTestCase {
    private let interval = Duration.seconds(15)

    /// Answers the revision command from a script (the last entry repeats) and the read command with one option.
    private final class Script {
        var revisions: [String]
        var failReads = 0
        var failRevisions = 0
        private(set) var revisionCalls = 0
        private(set) var readCalls = 0
        private(set) var options: [[String: String]] = []
        func record(_ value: [String: String]) { options.append(value) }

        init(revisions: [String]) { self.revisions = revisions }

        struct Failure: Error {}

        func run(_ command: String) async throws -> String {
            if command == TmuxConfigMonitor.revisionCommand {
                revisionCalls += 1
                if failRevisions > 0 { failRevisions -= 1; throw Failure() }
                let index = min(revisionCalls - 1, revisions.count - 1)
                return revisions[index] + "\n"
            }
            XCTAssertEqual(command, TmuxConfigMonitor.readCommand)
            readCalls += 1
            if failReads > 0 { failReads -= 1; throw Failure() }
            return "@voicemux-font-size \(readCalls)\n"
        }
    }

    private func makeMonitor(_ script: Script, clock: ManualClock) -> TmuxConfigMonitor {
        let monitor = TmuxConfigMonitor(run: { try await script.run($0) }, clock: clock, pollInterval: interval)
        monitor.onOptions = { script.record($0) }
        return monitor
    }

    private func settle(until condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// Lets work that should NOT happen have time to happen.
    private func quiet() async { try? await Task.sleep(for: .milliseconds(120)) }

    private func tick(_ clock: ManualClock) async {
        clock.advance(by: interval)
        await quiet()
    }

    func testReadsOnStart() async {
        let script = Script(revisions: ["a"])
        let monitor = makeMonitor(script, clock: ManualClock())
        monitor.start()
        await settle { script.options.count == 1 }
        XCTAssertEqual(script.options.first, ["@voicemux-font-size": "1"])
        monitor.stop()
    }

    func testPollRereadsOnlyWhenRevisionChanges() async {
        let script = Script(revisions: ["a", "a", "a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        await tick(clock)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 1)
        await tick(clock)
        await settle { script.readCalls == 2 }
        monitor.stop()
    }

    func testEmptyRevisionNeverLoops() async {
        let script = Script(revisions: [""])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        for _ in 0..<5 { await tick(clock) }
        XCTAssertGreaterThanOrEqual(script.revisionCalls, 5)
        XCTAssertEqual(script.readCalls, 1)
        monitor.stop()
    }

    func testFailedReadKeepsPolling() async {
        let script = Script(revisions: ["a", "b"])
        script.failReads = 1
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        await quiet()
        XCTAssertTrue(script.options.isEmpty)
        await tick(clock)
        await settle { script.readCalls == 2 }
        await settle { script.options.count == 1 }
        monitor.stop()
    }

    func testNoPollingInBackground() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        monitor.appDidEnterBackground()
        let calls = script.revisionCalls
        for _ in 0..<3 { await tick(clock) }
        XCTAssertEqual(script.revisionCalls, calls)
        XCTAssertEqual(script.readCalls, 1)
        monitor.stop()
    }

    func testForegroundRereads() async {
        let script = Script(revisions: ["a"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        monitor.appDidEnterBackground()
        monitor.appDidBecomeActive()
        await settle { script.readCalls == 2 }
        await tick(clock)
        await tick(clock)
        XCTAssertEqual(script.readCalls, 2)
        monitor.stop()
    }

    func testStopCancels() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        let monitor = makeMonitor(script, clock: clock)
        monitor.start()
        await settle { script.readCalls == 1 }
        monitor.stop()
        let calls = script.revisionCalls
        for _ in 0..<3 { await tick(clock) }
        XCTAssertEqual(script.revisionCalls, calls)
        monitor.appDidBecomeActive()
        await quiet()
        XCTAssertEqual(script.readCalls, 1)
    }

    func testDeallocatedMonitorStopsPolling() async {
        let script = Script(revisions: ["a", "b"])
        let clock = ManualClock()
        var monitor: TmuxConfigMonitor? = makeMonitor(script, clock: clock)
        monitor?.start()
        await settle { script.readCalls == 1 }
        monitor = nil
        let calls = script.revisionCalls
        for _ in 0..<3 { await tick(clock) }
        XCTAssertEqual(script.revisionCalls, calls)
    }
}
