import AVFoundation
import ElevenLabs
import Synchronization

/// Feeds the agent's output audio into an `AgentAudioLevelMeter`.
///
/// `didReceive` runs on the SDK's audio thread, so the meter sits behind a `Mutex` and
/// levels are handed to `onLevel` at most about 30 times per second.
final class AgentAudioLevelObserver: ConversationAudioObserver {
    private struct State {
        var meter = AgentAudioLevelMeter()
        var lastEmit: UInt64 = 0
    }

    private static let minimumInterval: UInt64 = 1_000_000_000 / 30

    private let state = Mutex(State())
    private let onLevel: @Sendable (Float) -> Void

    init(onLevel: @escaping @Sendable (Float) -> Void) {
        self.onLevel = onLevel
    }

    func didReceive(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        // Channel 0 only: a non-interleaved buffer keeps each channel separately, and the agent's
        // voice is the same on every channel. An interleaved buffer keeps all channels' samples
        // in channel 0, so it is read in full. No allocation happens on this thread.
        let count = buffer.format.isInterleaved ? frames * Int(buffer.format.channelCount) : frames
        let level: Float? = state.withLock { state in
            let value: Float
            if let channel = buffer.floatChannelData?[0] {
                value = state.meter.ingest(UnsafeBufferPointer(start: channel, count: count))
            } else if let channel = buffer.int16ChannelData?[0] {
                var sum: Float = 0
                for index in 0..<count {
                    let sample = Float(channel[index]) / Float(Int16.max)
                    sum += sample * sample
                }
                value = state.meter.ingest(sumOfSquares: sum, count: count)
            } else {
                return nil
            }
            guard now &- state.lastEmit >= Self.minimumInterval else { return nil }
            state.lastEmit = now
            return value
        }
        if let level { onLevel(level) }
    }
}
