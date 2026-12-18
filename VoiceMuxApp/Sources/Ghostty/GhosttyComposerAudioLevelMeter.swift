import Accelerate
import AVFoundation

/// How loud the voice is, 0...1, for the dictating microphone's fill. Dictation records without the system's gain, so
/// a voice at arm's length peaks near -40 dBFS. The level is measured above the room's own noise: a floor that drops
/// at once to a quieter buffer and rises slowly, so a quiet room reads empty and a voice fills the microphone
/// whatever the distance. Loud speech eases towards full instead of pinning there.
struct GhosttyComposerAudioLevelMeter {
    /// Where the floor starts: a quiet room with the system's gain off.
    static let startingFloor: Float = -60
    /// Decibels the floor rises per reading (one about every 75 ms) while the room is louder than it, about 2 dB/s.
    static let floorRise: Float = 0.15
    /// The floor never climbs past this, so a long run of steady speech still shows.
    static let highestFloor: Float = -45
    /// Decibels above the floor that still read as the room.
    static let gate: Float = 6
    /// Decibels above the gate that read as half full.
    static let halfLevel: Float = 15

    private(set) var floor = startingFloor

    mutating func level(for buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let samples = buffer.floatChannelData?.pointee, buffer.frameLength > 0 else { return 0 }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(buffer.frameLength))
        return level(peakDecibels: 20 * log10(max(peak, 0.000_001)))
    }

    mutating func level(peakDecibels decibels: Float) -> CGFloat {
        floor = decibels < floor ? decibels : min(floor + Self.floorRise, decibels, Self.highestFloor)
        let above = max(0, decibels - floor - Self.gate)
        return CGFloat(above / (above + Self.halfLevel))
    }
}
