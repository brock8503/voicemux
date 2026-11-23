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
        var raw: Float = 0
        if !samples.isEmpty {
            var sum: Float = 0
            for sample in samples { sum += sample * sample }
            raw = min(1, (sum / Float(samples.count)).squareRoot() * Float(2).squareRoot())
        }
        let coefficient = raw > level ? Self.attack : Self.release
        level = min(1, max(0, level + (raw - level) * coefficient))
        return level
    }
}
