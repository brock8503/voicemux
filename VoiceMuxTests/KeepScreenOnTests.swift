import XCTest
@testable import VoiceMux

/// The idle timer's one owner: the screen stays on while the app is active and any reason holds.
@MainActor
final class KeepScreenOnTests: XCTestCase {
    private final class FakeIdleTimer: IdleTimerControlling {
        var isIdleTimerDisabled = false
    }

    private let timer = FakeIdleTimer()
    private lazy var controller = ScreenAwakeController { [timer] in timer }

    /// Turning Keep Screen On on keeps the screen on; going to the background, or turning it off, lets it sleep.
    func testKeepScreenOnFollowsTheSettingAndTheApp() {
        controller.set(.keepScreenOn, true)
        XCTAssertTrue(timer.isIdleTimerDisabled)

        controller.setAppActive(false)
        XCTAssertFalse(timer.isIdleTimerDisabled, "the background left the screen held on")

        controller.setAppActive(true)
        XCTAssertTrue(timer.isIdleTimerDisabled, "coming back didn't hold the screen on again")

        controller.set(.keepScreenOn, false)
        XCTAssertFalse(timer.isIdleTimerDisabled, "turning it off left the screen held on")
    }

    /// Dictation keeps the screen on whatever the setting, and ending it goes back to what the setting says.
    func testDictationKeepsTheScreenOnAndEndingItRestoresTheSetting() {
        let dictation = ScreenAwakeReason.dictation(ObjectIdentifier(self))

        controller.set(dictation, true)
        XCTAssertTrue(timer.isIdleTimerDisabled, "dictation with Keep Screen On off let the screen lock")
        controller.set(dictation, false)
        XCTAssertFalse(timer.isIdleTimerDisabled)

        controller.set(.keepScreenOn, true)
        controller.set(dictation, true)
        controller.set(dictation, false)
        XCTAssertTrue(timer.isIdleTimerDisabled, "ending dictation turned off Keep Screen On's hold")
    }

    /// Reasons combine: the screen sleeps only once none holds.
    func testTheScreenSleepsOnlyOnceNoReasonHolds() {
        let terminal = ScreenAwakeReason.dictation(ObjectIdentifier(NSObject()))
        controller.set(.voiceSession, true)
        controller.set(terminal, true)
        controller.set(.voiceSession, false)
        XCTAssertTrue(timer.isIdleTimerDisabled, "voice ending dropped dictation's hold")
        controller.set(terminal, false)
        XCTAssertFalse(timer.isIdleTimerDisabled)
        XCTAssertTrue(controller.reasons.isEmpty)
    }

    /// In the background nothing holds the screen on; back in front, the reasons still standing apply again.
    func testTheBackgroundLetsTheScreenSleepWhileDictating() {
        controller.set(.voiceSession, true)
        controller.setAppActive(false)
        XCTAssertFalse(timer.isIdleTimerDisabled)
        controller.setAppActive(true)
        XCTAssertTrue(timer.isIdleTimerDisabled)
    }

    /// A voice conversation holds the screen on from connecting until it ends; a text one doesn't.
    func testAVoiceConversationKeepsTheScreenOnUntilItEnds() async {
        let session = AgentSession(
            transportFactory: { ScriptedAgentTransport(script: .liveOnStart) }, contextProvider: { [:] }
        )
        session.screenAwake = controller

        await session.launch(mode: .text)
        XCTAssertFalse(controller.reasons.contains(.voiceSession), "a text conversation held the screen on")

        await session.launch(mode: .voice)
        XCTAssertTrue(controller.reasons.contains(.voiceSession))
        XCTAssertTrue(timer.isIdleTimerDisabled)

        await session.end(reason: "Done")
        XCTAssertFalse(controller.reasons.contains(.voiceSession))
        XCTAssertFalse(timer.isIdleTimerDisabled)
    }
}
