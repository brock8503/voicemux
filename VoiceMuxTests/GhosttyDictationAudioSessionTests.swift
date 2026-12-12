import Foundation
@testable import VoiceMux
import XCTest

/// The mic's touch-down turns the audio session on, so it is ready by the time the tap completes, but only the tap
/// starts capture: a touch that is cancelled or slides off turns it off again, letting other audio come back.
@MainActor
final class GhosttyDictationAudioSessionTests: XCTestCase {
    private var audio: FakeAudioSession!
    private var session: GhosttyDictationAudioSession!

    override func setUp() async throws {
        audio = FakeAudioSession()
        session = GhosttyDictationAudioSession(audio: audio, releaseGrace: .zero, unclaimedTapHold: .seconds(30))
    }

    func testTouchDownActivatesTheSessionBeforeTheTapCompletes() async {
        session.pressChanged(true)
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate"], "touch-down didn't turn the audio session on")

        var started = false
        session.tapped { started = true }
        XCTAssertTrue(started)
        try? session.acquireForCapture()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate"], "the capture turned the session on again, or off")
    }

    func testACancelledTouchDeactivatesNotifyingOthersAndStartsNoCapture() async {
        var started = false
        session.pressChanged(true)
        session.pressChanged(false)
        await session.settleRelease()
        await session.drain()
        XCTAssertFalse(started)
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
        XCTAssertEqual(session.holdCount, 0, "a cancelled touch left the session held")
        session.tapped { started = true }
        XCTAssertTrue(started, "a later tap still starts")
    }

    func testASecondTouchWhileActivatingIsSafe() async {
        session.pressChanged(true)
        session.pressChanged(true)
        session.pressChanged(false)
        session.tapped {}
        await session.settleRelease()
        try? session.acquireForCapture()
        await session.drain()
        XCTAssertEqual(session.holdCount, 1, "the capture should hold the session alone")
        session.releaseForCapture()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
    }

    func testATappedTouchHoldsTheSessionUntilTheCaptureTakesItOver() async {
        session.pressChanged(true)
        session.pressChanged(false)
        session.tapped {}
        await session.settleRelease()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate"], "the session went off between the tap and the capture")
        try? session.acquireForCapture()
        session.releaseForCapture()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
    }

    func testATapWhoseCaptureNeverStartsLetsTheSessionGo() async throws {
        session = GhosttyDictationAudioSession(audio: audio, releaseGrace: .zero, unclaimedTapHold: .milliseconds(50))
        session.pressChanged(true)
        session.pressChanged(false)
        session.tapped {}
        try await Task.sleep(for: .milliseconds(200))
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
    }

    func testACaptureWithNoTouchActivatesAndDeactivatesItself() async {
        try? session.acquireForCapture()
        session.releaseForCapture()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
    }
}

private final class FakeAudioSession: GhosttyAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] { lock.withLock { recorded } }

    func activateForDictation() throws { lock.withLock { recorded.append("activate") } }
    func deactivateNotifyingOthers() throws { lock.withLock { recorded.append("deactivate notifying others") } }
}
