import Foundation

/// Turns PCM buffers into a smoothed 0...1 level for the voice UI.
///
/// The raw level is the RMS scaled by the square root of two, so a full-scale sine reads 1.
/// A rising level moves 60% of the way to the raw level per buffer (attack), a falling one 15%
/// (release), so the meter jumps up quickly and settles slowly.
struct AgentAudioLevelMeter: Sendable {
    static let attack: Float = 0.6
    static let release: Float = 0.15

    private(set) var level: Float = 0

    mutating func ingest(_ samples: UnsafeBufferPointer<Float>) -> Float {
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return ingest(sumOfSquares: sum, count: samples.count)
    }

    /// Same as `ingest(_:)` for samples already reduced to their sum of squares, so a caller
    /// converting another sample format needs no temporary buffer.
    mutating func ingest(sumOfSquares: Float, count: Int) -> Float {
        let raw = count > 0 ? min(1, (sumOfSquares / Float(count)).squareRoot() * Float(2).squareRoot()) : 0
        let coefficient = raw > level ? Self.attack : Self.release
        level = min(1, max(0, level + (raw - level) * coefficient))
        return level
    }
}
