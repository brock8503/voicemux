import UIKit
import XCTest
@testable import VoiceMux

/// The dictating microphone through a quiet room, a voice at arm's length and a loud voice, for the clip and
/// stills: dictation starts from the composer's mic, shows Stop for the whole room, and Stop brings the mic back
/// (was ComposerMicLevelRoomUITests). The meter's maths is ComposerMicLevelMeterTests'; this checks the levels the
/// room's readings leave in the model the drawn mic fills from.
@MainActor
final class ComposerMicLevelRoomAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheMicrophoneFillsWithAVoiceAndNotWithTheRoom() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_DEBUG_DICTATION_TRANSCRIPT": "hello",
            "VOICEMUX_DEBUG_DICTATION_HEARING_MS": "60000",
            "VOICEMUX_DEBUG_DICTATION_LEVELS": "room",
            "VOICEMUX_UI_TEST_THEME": "dracula"
        ])
        expectButton("terminal.composer.toggle", timeout: 5)
        XCTAssertTrue(TouchDriver.tap("terminal.composer.toggle"), "no composer toggle")
        expectButton("terminal.composer.mic", timeout: 3)
        AppHarness.waitForTransitions()
        XCTAssertTrue(TouchDriver.tap("terminal.composer.mic"), "no mic")
        expectButton("terminal.composer.dictation.stop", timeout: 3)
        // The room starts with dictation: time each still from here, by the room's own phases.
        let start = Date()
        guard let levels = AppHarness.model?.composer.dictationController.audioLevelModel else {
            return XCTFail("no composer level model")
        }
        typealias Room = GhosttyDebugComposerDictationRoom
        let loudEnds = Room.quiet + Room.speech + Room.loud
        let phases = [
            Phase(name: "quiet room", second: Room.quiet / 2, fill: 0...0.1),
            Phase(name: "speech", second: Room.quiet + (Room.speech / 2), fill: 0.12...0.9),
            Phase(name: "loud", second: Room.quiet + Room.speech + (Room.loud / 2), fill: 0.3...0.9),
            Phase(name: "loud later", second: loudEnds - 1, fill: 0.3...0.9)
        ]
        for phase in phases {
            AppHarness.spin(timeout: max(0, phase.second - Date().timeIntervalSince(start)))
            // Speech at arm's length reads about 0.14 here, as the meter's floor rises under it; the room under 0.1.
            // The fill over the last half second (10 readings, 50 ms apart): the room stays empty, a voice fills
            // it, and a loud voice doesn't pin it full.
            let peak = levels.levels.suffix(10).max() ?? 0
            XCTAssertTrue(phase.fill.contains(peak), "\(phase.name) filled to \(peak), not \(phase.fill)")
            AppHarness.attachScreenshot(phase.name, to: self)
            XCTAssertNotNil(AXDriver.find("terminal.composer.dictation.stop"), "Stop went during \(phase.name)")
        }
        XCTAssertTrue(TouchDriver.tap("terminal.composer.dictation.stop"), "no Stop to press")
        expectButton("terminal.composer.mic", timeout: 3)
        XCTAssertTrue(AXDriver.waitForAbsence("terminal.composer.dictation.stop", timeout: 3), "Stop stayed")
    }

    private struct Phase {
        let name: String
        let second: TimeInterval
        let fill: ClosedRange<CGFloat>
    }

    private func expectButton(_ key: String, timeout: TimeInterval, line: UInt = #line) {
        guard let element = AXDriver.waitForSettled(key, timeout: timeout) else {
            return XCTFail("no \(key)", line: line)
        }
        XCTAssertTrue(element.accessibilityTraits.contains(.button), "\(key) isn't a button", line: line)
    }
}
