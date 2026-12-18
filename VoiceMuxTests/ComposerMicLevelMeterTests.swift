import XCTest
@testable import VoiceMux

/// The dictating microphone's level is measured above the room's noise, so a voice at arm's length fills it.
@MainActor
final class ComposerMicLevelMeterTests: XCTestCase {
    func testAQuietRoomReadsEmpty() {
        var meter = GhosttyComposerAudioLevelMeter()
        for reading in 0..<80 {
            let level = meter.level(peakDecibels: -58 + Float(reading % 5) - 2)
            XCTAssertLessThan(level, 0.05, "reading \(reading)")
        }
    }

    func testAVoiceAtArmsLengthFillsAboutHalf() {
        var meter = GhosttyComposerAudioLevelMeter()
        for _ in 0..<20 { _ = meter.level(peakDecibels: -58) }
        let level = meter.level(peakDecibels: -40)
        XCTAssertGreaterThan(level, 0.4)
        XCTAssertLessThan(level, 0.6)
    }

    func testALoudVoiceDoesNotPinFull() {
        var meter = GhosttyComposerAudioLevelMeter()
        for _ in 0..<20 { _ = meter.level(peakDecibels: -58) }
        XCTAssertLessThan(meter.level(peakDecibels: -10), 0.85)
        XCTAssertGreaterThan(meter.level(peakDecibels: -10), meter.level(peakDecibels: -25))
    }

    func testTheFloorDropsAtOnceAndRisesSlowly() {
        var meter = GhosttyComposerAudioLevelMeter()
        _ = meter.level(peakDecibels: -70)
        XCTAssertEqual(meter.floor, -70)
        for _ in 0..<20 { _ = meter.level(peakDecibels: -40) }
        XCTAssertEqual(meter.floor, -67, accuracy: 0.01)
    }

    func testSteadySpeechNeverBecomesTheFloor() {
        var meter = GhosttyComposerAudioLevelMeter()
        for _ in 0..<1000 { _ = meter.level(peakDecibels: -30) }
        XCTAssertEqual(meter.floor, GhosttyComposerAudioLevelMeter.highestFloor)
        XCTAssertGreaterThan(meter.level(peakDecibels: -30), 0.3)
    }

    func testSilenceLeavesTheCapsuleEmptyAndFullStaysInsideIt() {
        XCTAssertLessThanOrEqual(GhosttyComposerMicLevelFill.fillHeight(0), 0.41)
        XCTAssertLessThanOrEqual(GhosttyComposerMicLevelFill.fillHeight(1), 0.94 + 1e-9)
        XCTAssertGreaterThan(GhosttyComposerMicLevelFill.fillHeight(0.5), 0.6)
    }
}
