import Foundation
@testable import VoiceMux
import UIKit
import XCTest

/// "Prepare microphone early" prepares the engine on the mic's touch-down, after the session is on, never on the
/// warm-up: launch, the app coming back, the composer opening and the drawer appearing set no category and read no
/// input, so other apps' audio or video playback (isOtherAudioPlaying), picture-in-picture included, plays on
/// until the mic is touched.
@MainActor
final class GhosttyEarlyMicrophoneTouchDownTests: XCTestCase {
    private var log: CallLog!
    private var session: GhosttyDictationAudioSession!

    override func setUp() async throws {
        log = CallLog()
        let log = log!
        session = GhosttyDictationAudioSession(
            audio: LoggedAudioSession(log: log), releaseGrace: .zero, unclaimedTapHold: .milliseconds(50),
            prepareEngine: { log.append("prepare engine") },
            releaseEngine: { log.append("release engine \($0)") }
        )
    }

    func testTouchDownPreparesTheEngineOnceTheSessionIsOn() async {
        session.pressChanged(true)
        await session.drain()
        XCTAssertEqual(log.calls, ["activate", "prepare engine"])
        session.tapped {}
        try? session.acquireForCapture()
        await session.drain()
        XCTAssertEqual(log.calls, ["activate", "prepare engine"], "the capture let the touch's engine go")
    }

    func testACancelledTouchLetsTheEngineGoBeforeTheSession() async {
        session.pressChanged(true)
        session.pressChanged(false)
        await session.settleRelease()
        await session.drain()
        XCTAssertEqual(
            log.calls, ["activate", "prepare engine", "release engine touchCancelled", "deactivate notifying others"]
        )
    }

    func testATapWhoseCaptureNeverStartsLetsTheEngineGo() async throws {
        session.pressChanged(true)
        session.pressChanged(false)
        session.tapped {}
        try await Task.sleep(for: .milliseconds(200))
        await session.drain()
        XCTAssertEqual(
            log.calls, ["activate", "prepare engine", "release engine tapUnclaimed", "deactivate notifying others"]
        )
    }

    func testLaunchForegroundComposerAndDrawerLeaveOtherAppsAudioAndVideoPlaybackAlone() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("the analyzer backend needs iOS 26") }
        let defaults = UserDefaults.standard
        let wasOn = defaults.object(forKey: GhosttyMicrophoneEarly.defaultsKey)
        defaults.set(true, forKey: GhosttyMicrophoneEarly.defaultsKey)
        defer { defaults.set(wasOn, forKey: GhosttyMicrophoneEarly.defaultsKey) }
        let early = GhosttyMicrophoneEarly.shared
        let before = early.prepareRequests

        let center = NotificationCenter()
        let controller = GhosttyComposerDictationController(
            backend: GhosttySpeechAnalyzerComposerDictationBackend(), notificationCenter: center
        )
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        controller.prepare(.composerOpened)
        controller.prepare(.drawerAppeared)
        try await Task.sleep(for: .milliseconds(500))
        early.drain()

        XCTAssertEqual(early.prepareRequests, before, "the warm-up asked for the engine ahead of a touch")
        XCTAssertNil(early.takePrepared(), "an engine was prepared before the mic was touched")
    }
}

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] { lock.withLock { recorded } }
    func append(_ call: String) { lock.withLock { recorded.append(call) } }
}

private struct LoggedAudioSession: GhosttyAudioSessionControlling {
    let log: CallLog
    func activateForDictation() throws { log.append("activate") }
    func deactivateNotifyingOthers() throws { log.append("deactivate notifying others") }
}
