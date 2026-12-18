#if DEBUG
import Foundation

/// A room heard through the microphone with the system's gain off, for the dictating microphone's fill in UI tests
/// and clips (`VOICEMUX_DEBUG_DICTATION_LEVELS=room`): peak dBFS readings every 50 ms.
enum GhosttyDebugComposerDictationRoom {
    /// Seconds of a quiet room, then of speech at arm's length, then of loud speech; the room again after that.
    static let quiet = 3.0
    static let speech = 6.0
    static let loud = 5.0

    /// The peak in dBFS `time` seconds into dictation.
    static func peakDecibels(at time: Double) -> Float {
        let hiss = Float(sin(time * 37) * sin(time * 23)) * 2
        let syllables = Float(0.5 + (0.5 * sin(time * 11)))
        let phrases = Float(0.55 + (0.45 * sin(time * 1.7)))
        let voice = syllables * phrases
        switch time {
        case ..<quiet: return -58 + hiss
        case ..<(quiet + speech): return -48 + (12 * voice) + hiss
        case ..<(quiet + speech + loud): return -40 + (30 * voice) + hiss
        default: return -58 + hiss
        }
    }
}
#endif
