import SwiftUI
import XCTest
@testable import VoiceMux

/// Keep Screen On holds the idle timer off only while it is set and the app is active.
@MainActor
final class KeepScreenOnTests: XCTestCase {
    private final class FakeIdleTimer: IdleTimerControlling {
        var isIdleTimerDisabled = false
    }

    func testOnlyAnActiveAppWithTheSettingKeepsTheScreenOn() {
        XCTAssertTrue(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .active).disablesIdleTimer)
        XCTAssertFalse(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .inactive).disablesIdleTimer)
        XCTAssertFalse(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .background).disablesIdleTimer)
        XCTAssertFalse(KeepScreenOnPolicy(keepsScreenOn: false, scenePhase: .active).disablesIdleTimer)
    }

    /// Turning it on keeps the screen on; going to the background, or turning it off, lets the screen sleep again.
    func testTheIdleTimerFollowsTheSettingAndTheScenePhase() {
        let timer = FakeIdleTimer()
        KeepScreenOnModifier.apply(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .active), to: timer)
        XCTAssertTrue(timer.isIdleTimerDisabled)

        KeepScreenOnModifier.apply(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .background), to: timer)
        XCTAssertFalse(timer.isIdleTimerDisabled, "the background left the screen held on")

        KeepScreenOnModifier.apply(KeepScreenOnPolicy(keepsScreenOn: true, scenePhase: .active), to: timer)
        XCTAssertTrue(timer.isIdleTimerDisabled, "coming back didn't hold the screen on again")

        KeepScreenOnModifier.apply(KeepScreenOnPolicy(keepsScreenOn: false, scenePhase: .active), to: timer)
        XCTAssertFalse(timer.isIdleTimerDisabled, "turning it off left the screen held on")
    }
}
