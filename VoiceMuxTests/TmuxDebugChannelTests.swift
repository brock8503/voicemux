import XCTest
@testable import VoiceMux

@MainActor
final class TmuxDebugChannelTests: XCTestCase {
    func testFlushesOncePerSecond() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()

        harness.log("first")
        try await harness.waitUntil("the loop sleeps") { harness.sleeper.waiting == 1 }
        let beforeTick = await harness.text("app.log")
        XCTAssertNil(beforeTick, "nothing goes before the interval passes")
        harness.sleeper.tick()
        try await harness.waitUntil("first line sent") { await harness.text("app.log") == "first\n" }

        harness.log("second")
        harness.sleeper.tick()
        try await harness.waitUntil("second line sent") { await harness.text("app.log") == "first\nsecond\n" }
        XCTAssertTrue(harness.sleeper.durations.allSatisfy { $0 == .seconds(1) })
    }

    func testFeedStartIsToldAfterSubscribing() {
        let harness = TmuxDebugChannelHarness()
        var subscribedWhenTold: Bool?
        harness.channel.onFeedStart = { subscribedWhenTold = !harness.feedSinks.isEmpty }

        harness.channel.isEnabled = true

        XCTAssertEqual(subscribedWhenTold, true)
    }

    func testStopKeepsHeldLinesForTheNextChannel() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        harness.log("before the reconnect")

        harness.channel.stop()

        XCTAssertTrue(harness.feedSinks.isEmpty)
        XCTAssertFalse(harness.channel.isActive)
        XCTAssertEqual(harness.channel.inbox.takeBatch(), "before the reconnect\n")
    }

    func testHeldWhileDetachedAndSentAfterAttach() async throws {
        let harness = TmuxDebugChannelHarness()
        harness.channel.isEnabled = true
        harness.log("while away")

        harness.channel.isAttached = true
        try await harness.waitUntil("attached") { harness.channel.isActive }
        await harness.channel.flush()

        let text = await harness.text("app.log")
        XCTAssertEqual(text, "while away\n")
    }

    func testRotatesPastFiveMegabytes() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        try await harness.channel.prepareDirectories(key: TmuxDebugChannelHarness.key)
        let old = Data(repeating: UInt8(ascii: "a"), count: 4_999_990)
        _ = try await harness.sftpClient.appendData(old, toFileAtPath: "\(TmuxDebugChannelHarness.folder)/app.log")

        harness.log("this line passes five megabytes")
        await harness.channel.flush()

        let previous = try await harness.sftpClient.fileSize(atPath: "\(TmuxDebugChannelHarness.folder)/app.log.1")
        XCTAssertEqual(previous, 4_999_990)
        let current = await harness.text("app.log")
        XCTAssertEqual(current, "this line passes five megabytes\n")
    }

    func testTurningOffStopsAndDrops() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        harness.log("held")

        harness.channel.isEnabled = false

        XCTAssertTrue(harness.feedSinks.isEmpty, "the feed goes at once")
        XCTAssertEqual(harness.unsubscribedFeeds.count, 1)
        XCTAssertFalse(harness.channel.isActive)
        try await harness.waitUntil("shot subscription removed") {
            harness.commands.last == TmuxDebugPaths.unsubscribeCommand
        }
        harness.channel.isEnabled = true
        try await harness.waitUntil("attached again") { harness.channel.isActive }
        await harness.channel.flush()
        let text = await harness.text("app.log")
        XCTAssertNil(text, "held lines were dropped when it went off")
    }

    func testAnswersOnlyItsOwnClientOption() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()

        XCTAssertTrue(harness.commands.contains(
            "refresh-client -B 'voicemux-shot::#{@voicemux-shot-dev-pts-3}'"
        ))
        harness.channel.subscriptionChanged(name: "voicemux-app", value: "20261219-101500-0a1b")
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")

        try await harness.waitUntil("shot written") { await harness.exists("shots/20261219-101500-0a1b.png") }
        XCTAssertEqual(harness.snapshotCount, 1)
        let files = await harness.sftpClient.files.keys
        XCTAssertTrue(files.allSatisfy { $0.hasPrefix(TmuxDebugChannelHarness.folder + "/") })
    }

    func testShotIsRenamedIntoPlace() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()

        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")

        let shots = "\(TmuxDebugChannelHarness.folder)/shots"
        try await harness.waitUntil("shot written") {
            await harness.sftpClient.files["\(shots)/20261219-101500-0a1b.png"] != nil
        }
        let partFile = await harness.sftpClient.files["\(shots)/20261219-101500-0a1b.png.part"]
        XCTAssertNil(partFile)
        let renames = await harness.sftpClient.renames
        XCTAssertEqual(renames.last?.from, "\(shots)/20261219-101500-0a1b.png.part")
    }

    func testSameRequestIdAnsweredOnce() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()

        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b\n")
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "")

        try await harness.waitUntil("shot written") { await harness.exists("shots/20261219-101500-0a1b.png") }
        XCTAssertEqual(harness.snapshotCount, 1)
    }

    func testBackgroundedWritesError() async throws {
        let backgrounded = TmuxDebugShot.take(isAppActive: false, window: "window") { _ in
            XCTFail("a backgrounded app never draws")
            return Data([1])
        }
        XCTAssertEqual(backgrounded, .failed("app in background"))

        let harness = TmuxDebugChannelHarness()
        harness.shot = backgrounded
        try await harness.turnOnAndAttach()
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")

        try await harness.waitUntil("error written") {
            await harness.text("shots/20261219-101500-0a1b.error") == "app in background\n"
        }
        let png = await harness.exists("shots/20261219-101500-0a1b.png")
        XCTAssertFalse(png)
    }

    func testShotReasonsForNoWindowAndNothingDrawn() {
        XCTAssertEqual(TmuxDebugShot.take(isAppActive: true, window: String?.none) { _ in Data([1]) },
                       .failed("no window"))
        XCTAssertEqual(TmuxDebugShot.take(isAppActive: true, window: "window") { _ in nil }, .failed("nothing drawn"))
        XCTAssertEqual(TmuxDebugShot.take(isAppActive: true, window: "window") { _ in Data([1]) }, .png(Data([1])))
    }

    func testFailedAppendRequeuesWithoutLogging() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        harness.log("kept")
        await harness.sftpClient.failNextAppends(1)

        await harness.channel.flush()
        // VoiceMuxLog hands the channel's own failure line back through the feed.
        harness.log("2026-12-19T10:15:00.000Z warning tmux debugStream.sendFailed error_type=Failure")
        await harness.channel.flush()

        let text = await harness.text("app.log")
        XCTAssertEqual(text, "kept\n")
    }

    func testSubscribesOnlyWhileEnabledAndAttached() async throws {
        let harness = TmuxDebugChannelHarness()
        harness.channel.isAttached = true
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(harness.commands.isEmpty, "off, it asks tmux nothing")

        harness.channel.isEnabled = true
        try await harness.waitUntil("subscribed") { harness.channel.isActive }
        XCTAssertEqual(harness.commands.last, TmuxDebugPaths.subscribeCommand(key: TmuxDebugChannelHarness.key))

        harness.channel.isAttached = false
        XCTAssertFalse(harness.channel.isActive)
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")
        XCTAssertEqual(harness.snapshotCount, 0, "a detached session answers nothing")
    }

    func testRefusedSubscriptionLeavesItInactive() async throws {
        let harness = TmuxDebugChannelHarness()
        harness.refusesShotSubscription = true
        harness.channel.isEnabled = true
        harness.channel.isAttached = true

        try await harness.waitUntil("subscribe tried") {
            harness.commands.contains(TmuxDebugPaths.subscribeCommand(key: TmuxDebugChannelHarness.key))
        }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(harness.channel.isActive)
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")
        XCTAssertEqual(harness.snapshotCount, 0)
    }

    func testNeverTouchesVoicemuxRev() async throws {
        let harness = TmuxDebugChannelHarness()
        try await harness.turnOnAndAttach()
        harness.log("line")
        await harness.channel.flush()
        harness.channel.subscriptionChanged(name: TmuxDebugPaths.subscriptionName, value: "20261219-101500-0a1b")
        try await harness.waitUntil("shot written") { await harness.exists("shots/20261219-101500-0a1b.png") }
        harness.channel.isEnabled = false
        try await harness.waitUntil("unsubscribed") { harness.commands.last == TmuxDebugPaths.unsubscribeCommand }

        XCTAssertFalse(harness.commands.contains { $0.contains("@voicemux-rev") })
    }

    func testRequestIDsAreOnlyVoicemuxShotIds() {
        XCTAssertEqual(TmuxDebugPaths.requestID(fromValue: "20261219-101500-0a1b"), "20261219-101500-0a1b")
        XCTAssertEqual(TmuxDebugPaths.requestID(fromValue: " 20261219-101500-0a1b\n"), "20261219-101500-0a1b")
        XCTAssertNil(TmuxDebugPaths.requestID(fromValue: ""))
        XCTAssertNil(TmuxDebugPaths.requestID(fromValue: "../../etc/x"))
        XCTAssertNil(TmuxDebugPaths.requestID(fromValue: "20261219-101500-0A1B"))
        XCTAssertNil(TmuxDebugPaths.requestID(fromValue: "20261219-101500-0a1b/x"))
        XCTAssertNil(TmuxDebugPaths.requestID(fromValue: "2026121a-101500-0a1b"))
    }

    func testClientKeyMatchesTheAnnouncedOption() {
        XCTAssertEqual(TmuxDebugPaths.clientKey(forClient: "/dev/pts/3"), "dev-pts-3")
        XCTAssertEqual(TmuxDebugPaths.clientKey(forClient: "client-4021"), "client-4021")
        XCTAssertNil(TmuxDebugPaths.clientKey(forClient: "///"))
    }
}
