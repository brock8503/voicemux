#if DEBUG
@preconcurrency import AVFoundation
import SwiftUI

/// DEBUG only, and only with `VOICEMUX_DEBUG_SPEECH_PROBE=1`: proves the picked downloaded model transcribes on
/// this device. It speaks a sentence with the system voice into a buffer, never the speaker, feeds it to the model
/// as dictation would, and shows what the model heard. `ComposerSpeechModelProbeSoakUITests` (Nano) and
/// `SpeechModelParakeetSoakUITests` run it by hand on the M4s.
enum ComposerSpeechModelProbe {
    static let sentence = "Run the focused tests on the simulator."

    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["VOICEMUX_DEBUG_SPEECH_PROBE"] == "1"
    }

    /// With `VOICEMUX_DEBUG_DICTATION_SPEECH` set, dictation by a model that doesn't stream hears that text, spoken
    /// by the system voice at the pace it is spoken, in place of the microphone, so a UI test can watch the
    /// composer's words while it speaks.
    static var dictationSentence: String? {
        ProcessInfo.processInfo.environment["VOICEMUX_DEBUG_DICTATION_SPEECH"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The downloaded model the probe runs: the one picked, else Nano.
    static var model: ComposerSpeechModel {
        let picked = ComposerSpeechModel.current()
        return picked.needsDownload ? picked : .cohereNano
    }

    static func run() async -> String {
        do {
            let samples = try await spokenSamples(sentence)
            let text = model == .parakeetRealtime
                ? try await GhosttyParakeetDictationState().transcribe(samples)
                : try await GhosttyCohereNanoDictationState().transcribe(
                    samples, locale: Locale(identifier: "en_US"), id: 0
                )
            return "heard: \(text)"
        } catch {
            return "failed: \(error)"
        }
    }

    /// `text` as the system voice says it, as 16 kHz mono samples.
    static func spokenSamples(_ text: String) async throws -> [Float] {
        let recorder = GhosttyComposerSampleRecorder { _ in }
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        var attached = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    if !resumed {
                        resumed = true
                        continuation.resume()
                    }
                    return
                }
                if !attached {
                    attached = (try? recorder.attach(inputFormat: pcm.format)) != nil
                }
                _ = recorder.accept(pcm, at: AVAudioTime(sampleTime: 0, atRate: pcm.format.sampleRate))
            }
        }
        _ = synthesizer
        return recorder.samples
    }
}

/// The probe's row in the speech model list.
struct ComposerSpeechModelProbeRow: View {
    @State private var result = ""
    @State private var isRunning = false

    var body: some View {
        Button(isRunning ? "Probing…" : "Probe \(ComposerSpeechModelProbe.model.title)") {
            isRunning = true
            Task {
                result = await ComposerSpeechModelProbe.run()
                isRunning = false
            }
        }
        .disabled(isRunning)
        .accessibilityIdentifier("settings.speechModel.probe")
        Text(result)
            .font(VoiceMuxFont.footnote)
            .accessibilityIdentifier("settings.speechModel.probe.result")
            .accessibilityValue(result)
    }
}
#endif
