@preconcurrency import AVFoundation
import XCTest

@testable import VoiceMux

/// What takes the microphone away mid-dictation, told apart so dictation stops saying why.
final class GhosttyComposerCaptureLossTests: XCTestCase {
    private let session = AVAudioSession.sharedInstance()

    func testAnInterruptionThatBeginsIsALoss() {
        XCTAssertEqual(loss(AVAudioSession.interruptionNotification, [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue,
        ]), .interruption)
        XCTAssertNil(loss(AVAudioSession.interruptionNotification, [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
        ]))
    }

    /// The microphone going away (AirPods out of the ear, a headset unplugged) ends capture; a new device
    /// arriving doesn't by itself, since the engine reports its own configuration change if it must restart.
    func testOnlyTheInputGoingAwayIsARouteLoss() {
        XCTAssertEqual(loss(AVAudioSession.routeChangeNotification, [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
        ]), .inputRouteUnavailable)
        XCTAssertNil(loss(AVAudioSession.routeChangeNotification, [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue,
        ]))
    }

    func testEngineChangesAndMediaResetsAreLosses() {
        XCTAssertEqual(loss(.AVAudioEngineConfigurationChange, [:]), .engineConfigurationChange)
        XCTAssertEqual(loss(AVAudioSession.mediaServicesWereResetNotification, [:]), .mediaServicesReset)
        XCTAssertNil(loss(Notification.Name("SomethingElse"), [:]))
    }

    func testEachLossHasItsOwnMessageThatSaysToTryAgain() {
        let all: [GhosttyComposerCaptureLoss] = [
            .interruption, .inputRouteUnavailable, .engineConfigurationChange, .mediaServicesReset,
        ]
        XCTAssertEqual(Set(all.map(\.userMessage)).count, all.count)
        for loss in all { XCTAssertTrue(loss.userMessage.hasSuffix("Tap the mic to try again."), loss.userMessage) }
    }

    private func loss(_ name: Notification.Name, _ userInfo: [AnyHashable: Any]) -> GhosttyComposerCaptureLoss? {
        GhosttyComposerCaptureLoss(Notification(name: name, object: nil, userInfo: userInfo))
    }
}
