import Foundation
@testable import VoiceMux
import XCTest

/// A finger that slides off the mic and back on within the lift's grace is still one touch: the grace's release is
/// called off, so the session stays on under the finger instead of going off and on again at the tap.
@MainActor
final class GhosttyDictationAudioSessionRepressTests: XCTestCase {
    func testPressingAgainWithinTheGraceKeepsTheSessionOn() async throws {
        let audio = RepressFakeAudioSession()
        let session = GhosttyDictationAudioSession(
            audio: audio, releaseGrace: .milliseconds(50), unclaimedTapHold: .seconds(30)
        )
        session.pressChanged(true)
        session.pressChanged(false)
        session.pressChanged(true)
        try await Task.sleep(for: .milliseconds(200))
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate"], "the first lift's grace turned the session off under the finger")
        XCTAssertEqual(session.holdCount, 1)

        session.pressChanged(false)
        session.tapped {}
        try? session.acquireForCapture()
        await session.drain()
        XCTAssertEqual(session.holdCount, 1, "the capture should hold the session alone")
        session.releaseForCapture()
        await session.drain()
        XCTAssertEqual(audio.calls, ["activate", "deactivate notifying others"])
    }
}

private final class RepressFakeAudioSession: GhosttyAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] { lock.withLock { recorded } }

    func activateForDictation() throws { lock.withLock { recorded.append("activate") } }
    func deactivateNotifyingOthers() throws { lock.withLock { recorded.append("deactivate notifying others") } }
}
