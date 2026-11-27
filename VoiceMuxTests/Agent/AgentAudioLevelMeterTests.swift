import XCTest
@testable import VoiceMux

final class AgentAudioLevelMeterTests: XCTestCase {
    private func ingest(_ meter: inout AgentAudioLevelMeter, _ samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { meter.ingest($0) }
    }

    private func sine(amplitude: Float, count: Int = 480) -> [Float] {
        (0..<count).map { amplitude * sin(2 * .pi * Float($0) / 48) }
    }

    func testSilenceIsZero() {
        var meter = AgentAudioLevelMeter()
        let silence = [Float](repeating: 0, count: 480)
        for _ in 0..<5 { XCTAssertEqual(ingest(&meter, silence), 0) }
        XCTAssertEqual(ingest(&meter, []), 0)
    }

    func testFullScaleSineApproachesOne() {
        var meter = AgentAudioLevelMeter()
        var level: Float = 0
        for _ in 0..<10 { level = ingest(&meter, sine(amplitude: 1)) }
        XCTAssertGreaterThan(level, 0.95)
        XCTAssertLessThanOrEqual(level, 1)
    }

    func testReleaseIsSlowerThanAttack() {
        var meter = AgentAudioLevelMeter()
        let rise = ingest(&meter, sine(amplitude: 1))
        for _ in 0..<20 { _ = ingest(&meter, sine(amplitude: 1)) }
        let peak = ingest(&meter, sine(amplitude: 1))
        let fall = peak - ingest(&meter, [Float](repeating: 0, count: 480))
        XCTAssertEqual(rise, 0.6, accuracy: 0.01)
        XCTAssertEqual(fall, peak * 0.15, accuracy: 0.01)
        XCTAssertLessThan(fall, rise)
    }

    func testSumOfSquaresMatchesSamples() {
        let samples = sine(amplitude: 0.5)
        var fromSamples = AgentAudioLevelMeter()
        var fromSum = AgentAudioLevelMeter()
        let sum = samples.reduce(0) { $0 + $1 * $1 }
        XCTAssertEqual(ingest(&fromSamples, samples), fromSum.ingest(sumOfSquares: sum, count: samples.count), accuracy: 1e-6)
        XCTAssertEqual(fromSum.ingest(sumOfSquares: 0, count: 0), fromSamples.ingest(UnsafeBufferPointer(start: nil, count: 0)), accuracy: 1e-6)
    }
}
