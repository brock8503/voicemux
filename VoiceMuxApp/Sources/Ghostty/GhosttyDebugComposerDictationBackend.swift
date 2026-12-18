#if DEBUG
import Foundation

struct GhosttyDebugComposerDictationConfiguration: Sendable {
    let transcript: String?
    /// What the recogniser hears on the way to `transcript`, one hearing at a time
    /// (`VOICEMUX_DEBUG_DICTATION_HEARINGS`, split at "|"), for the live text; none hears it all at once.
    var hearings: [String] = []
    /// Milliseconds between hearings (`VOICEMUX_DEBUG_DICTATION_HEARING_MS`).
    var hearingGap = 700
    /// A speech-like input level every 50 ms while dictation runs (`VOICEMUX_DEBUG_DICTATION_LEVELS=1`), so the
    /// microphone's fill moves as it would with a voice.
    var speaksLevels = false
    /// The levels of a quiet room, a voice and a loud voice, through the app's own meter
    /// (`VOICEMUX_DEBUG_DICTATION_LEVELS=room`).
    var speaksRoom = false
    /// The microphone is off: dictation fails before it starts, with the toast that opens Settings.
    var microphoneDenied = false

    static func current(
        environment: [String: String] = VoiceMuxProcessEnvironment.current
    ) -> GhosttyDebugComposerDictationConfiguration? {
        if environment["VOICEMUX_DEBUG_DICTATION_MIC_DENIED"] == "1" {
            return GhosttyDebugComposerDictationConfiguration(transcript: nil, microphoneDenied: true)
        }
        if environment["VOICEMUX_DEBUG_DICTATION_NO_SPEECH"] == "1" {
            return GhosttyDebugComposerDictationConfiguration(transcript: nil)
        }
        guard let transcript = environment["VOICEMUX_DEBUG_DICTATION_TRANSCRIPT"],
              !transcript.isEmpty else {
            return nil
        }
        let hearings = environment["VOICEMUX_DEBUG_DICTATION_HEARINGS"]?
            .split(separator: "|").map(String.init) ?? []
        return GhosttyDebugComposerDictationConfiguration(
            transcript: transcript,
            hearings: hearings,
            hearingGap: environment["VOICEMUX_DEBUG_DICTATION_HEARING_MS"].flatMap { Int($0) } ?? 700,
            speaksLevels: environment["VOICEMUX_DEBUG_DICTATION_LEVELS"] == "1",
            speaksRoom: environment["VOICEMUX_DEBUG_DICTATION_LEVELS"] == "room"
        )
    }
}

extension GhosttyComposerDictationAuthorizationClient {
    static let debugAuthorized = Self(
        knownResult: { _ in .authorized },
        requestSpeechAuthorization: { .authorized },
        requestMicrophoneAuthorization: { true }
    )

    static let debugMicrophoneDenied = Self(
        knownResult: { _ in .microphoneDenied },
        requestSpeechAuthorization: { .authorized },
        requestMicrophoneAuthorization: { false }
    )
}

final class GhosttyDebugComposerDictationBackend:
    GhosttyComposerDictationBackendProtocol,
    @unchecked Sendable
{
    let requiresSpeechRecognitionAuthorization = false

    private final class Run {
        let id: UInt64
        let handler: @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        var startWork: DispatchWorkItem?
        var hypothesisWork: DispatchWorkItem?
        var deliveredHypothesis = false
        var levelMeter = GhosttyComposerAudioLevelMeter()

        init(
            id: UInt64,
            handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        ) {
            self.id = id
            self.handler = handler
        }

        func cancel() {
            startWork?.cancel()
            hypothesisWork?.cancel()
        }
    }

    private let configuration: GhosttyDebugComposerDictationConfiguration
    private let queue = DispatchQueue(label: "io.github.brock8503.voicemux.composer-dictation-debug")
    private var activeRun: Run?

    init(configuration: GhosttyDebugComposerDictationConfiguration) {
        self.configuration = configuration
    }

    func prepare(locale: Locale) {}

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            activeRun?.cancel()

            let run = Run(id: id, handler: handler)
            activeRun = run
            let startWork = DispatchWorkItem { [weak self, weak run] in
                guard let self,
                      let run,
                      activeRun === run else {
                    return
                }

                run.handler(.started)
                for index in 0..<GhosttyComposerAudioLevelModel.historyCapacity {
                    run.handler(.audioLevel(0.14 + (CGFloat(index % 7) * 0.1)))
                }
                if configuration.speaksLevels { speakLevel(at: 0, of: run) }
                if configuration.speaksRoom { hearRoom(at: 0, of: run) }

                guard let transcript = configuration.transcript else { return }
                let hypothesisWork = DispatchWorkItem { [weak self, weak run] in
                    guard let self,
                          let run,
                          activeRun === run else {
                        return
                    }
                    run.deliveredHypothesis = configuration.hearings.isEmpty
                    run.handler(.hypothesis(configuration.hearings.first ?? transcript))
                    scheduleHearing(1, of: run)
                }
                run.hypothesisWork = hypothesisWork
                queue.asyncAfter(
                    deadline: .now() + .milliseconds(350),
                    execute: hypothesisWork
                )
            }
            run.startWork = startWork
            queue.asyncAfter(
                deadline: .now() + .milliseconds(180),
                execute: startWork
            )
        }
    }

    /// Delivers the hearing at `index`, then the next, until the transcript itself.
    private func scheduleHearing(_ index: Int, of run: Run) {
        guard index > 0, index <= configuration.hearings.count, let transcript = configuration.transcript else {
            return
        }
        let work = DispatchWorkItem { [weak self, weak run] in
            guard let self, let run, activeRun === run else { return }
            let isLast = index == configuration.hearings.count
            run.deliveredHypothesis = isLast
            run.handler(.hypothesis(isLast ? transcript : configuration.hearings[index]))
            scheduleHearing(index + 1, of: run)
        }
        run.hypothesisWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(configuration.hearingGap), execute: work)
    }

    /// Syllables within phrases: a level every 50 ms while the run lasts.
    private func speakLevel(at tick: Int, of run: Run) {
        guard activeRun === run else { return }
        let time = Double(tick) * 0.05
        let syllables = 0.5 + (0.5 * sin(time * 11))
        let phrases = 0.55 + (0.45 * sin(time * 1.7))
        run.handler(.audioLevel(CGFloat(min(1, max(0, 0.12 + (0.8 * syllables * phrases))))))
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self, weak run] in
            guard let self, let run else { return }
            speakLevel(at: tick + 1, of: run)
        }
    }

    /// The room's peak every 50 ms, through the meter the real backends use.
    private func hearRoom(at tick: Int, of run: Run) {
        guard activeRun === run else { return }
        let decibels = GhosttyDebugComposerDictationRoom.peakDecibels(at: Double(tick) * 0.05)
        run.handler(.audioLevel(run.levelMeter.level(peakDecibels: decibels)))
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self, weak run] in
            guard let self, let run else { return }
            hearRoom(at: tick + 1, of: run)
        }
    }

    func finish(id: UInt64) {
        queue.async { [weak self] in
            guard let self,
                  let run = activeRun,
                  run.id == id else {
                return
            }

            // Like a recognizer's final result, a stop delivers the transcript
            // even if the hypothesis hasn't arrived yet.
            if let transcript = configuration.transcript, !run.deliveredHypothesis {
                run.hypothesisWork?.cancel()
                run.deliveredHypothesis = true
                run.handler(.hypothesis(transcript))
            }
            activeRun = nil
            run.handler(.completed)
        }
    }

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            guard let self else {
                completion()
                return
            }
            if activeRun?.id == id {
                activeRun?.cancel()
                activeRun = nil
            }
            completion()
        }
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        queue.async { [weak self] in
            self?.activeRun?.cancel()
            self?.activeRun = nil
            completion()
        }
    }
}
#endif
