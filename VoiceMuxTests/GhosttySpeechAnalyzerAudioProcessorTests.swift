import AVFoundation
import Speech
@testable import VoiceMux
import XCTest

/// Listening shows once the microphone has started, before its first buffer: the audio in that buffer, which began
/// when the microphone started, still reaches the analyzer, held until it reads, so nothing said after "listening"
/// is lost.
@available(iOS 26.0, *)
final class GhosttySpeechAnalyzerAudioProcessorTests: XCTestCase {
    func testTheFirstBuffersAudioReachesTheAnalyzerThoughItReadsLater() async throws {
        let microphone = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let analyzer = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)
        )
        let (input, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let processor = try GhosttySpeechAnalyzerAudioProcessor(
            inputFormat: microphone, analyzerFormat: analyzer, continuation: continuation, onLevel: { _ in }
        )
        let first = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: microphone, frameCapacity: 4_800))
        first.frameLength = 4_800
        let samples = try XCTUnwrap(first.floatChannelData?[0])
        for frame in 0..<4_800 { samples[frame] = sin(Float(frame) * 0.05) * 0.5 }

        XCTAssertTrue(processor.accept(first, at: AVAudioTime(sampleTime: 0, atRate: 48_000)))
        XCTAssertTrue(processor.finish())

        // The analyzer starts reading only now, after the buffer came in.
        var frames: AVAudioFrameCount = 0
        for await item in input { frames += item.buffer.frameLength }
        // 100 ms at 16 kHz, give or take the converter's edge.
        XCTAssertEqual(Double(frames), 1_600, accuracy: 16, "the first buffer's audio didn't all reach the analyzer")
    }
}
