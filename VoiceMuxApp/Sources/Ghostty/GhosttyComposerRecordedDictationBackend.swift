@preconcurrency import AVFoundation
import VoiceMuxSpeechModels

/// Dictation by a downloaded model that hears the whole recording once you tap Stop (Settings' "Cohere
/// Transcribe Nano"). It records 16 kHz mono audio while you speak, then transcribes it in one pass, so the
/// composer shows the words only after Stop. The model loads while you speak; the first load can take a while.
final class GhosttyComposerRecordedDictationBackend: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
    let requiresSpeechRecognitionAuthorization = false
    private let state = GhosttyCohereNanoDictationState()

    func prepare(locale _: Locale) {
        Task { await state.warmUp() }
    }

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt _: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        Task { await state.start(id: id, locale: locale, handler: handler) }
    }

    func finish(id: UInt64) {
        Task { await state.finish(id: id) }
    }

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        Task {
            await state.cancel(id: id)
            completion()
        }
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        Task {
            await state.cancel(id: nil)
            completion()
        }
    }
}

actor GhosttyCohereNanoDictationState {
    private final class Run {
        let id: UInt64
        let locale: Locale
        let handler: @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        let recorder: GhosttyComposerSampleRecorder
        let capture = GhosttyComposerAudioCaptureSession()
        var isTranscribing = false

        init(
            id: UInt64,
            locale: Locale,
            handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void,
            recorder: GhosttyComposerSampleRecorder
        ) {
            self.id = id
            self.locale = locale
            self.handler = handler
            self.recorder = recorder
        }
    }

    private var run: Run?
    private var models: CoherePipeline.LoadedModels?
    private var loading: Task<CoherePipeline.LoadedModels, Error>?
    private let pipeline = CoherePipeline()

    /// Loads the model ahead of a dictation, if it is downloaded.
    func warmUp() async {
        guard ComposerSpeechModelFiles.isReady(.cohereNano) else { return }
        _ = try? await loadedModels()
    }

    func start(
        id: UInt64,
        locale: Locale,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) async {
        cancelRun()
        let recorder = GhosttyComposerSampleRecorder { [weak self] level in
            Task { await self?.publishLevel(level, runID: id) }
        }
        let run = Run(id: id, locale: locale, handler: handler, recorder: recorder)
        self.run = run
        VoiceMuxLog.info(.dictation, "start.step", ["backend": "cohereNano", "step": "capture.begin", "id": id])
        Task { await warmUp() }
        do {
            _ = try await run.capture.begin(
                makeConsumer: { format in try recorder.attach(inputFormat: format) },
                onStarted: { [weak self] in Task { await self?.captureStarted(runID: id) } },
                onFailure: { [weak self] loss in Task { await self?.captureFailed(runID: id, loss: loss) } }
            )
        } catch {
            guard self.run === run else { return }
            self.run = nil
            handler(.failed("The microphone couldn’t start. Try again."))
        }
    }

    func finish(id: UInt64) async {
        guard let run, run.id == id, !run.isTranscribing else { return }
        run.isTranscribing = true
        let inputFinished = await withCheckedContinuation { continuation in
            run.capture.finish { continuation.resume(returning: $0) }
        }
        guard self.run === run else { return }
        guard inputFinished else { return end(run, with: .recognitionFailed) }
        do {
            let text = try await transcribe(run.recorder.samples, locale: run.locale, id: id)
            guard self.run === run else { return }
            if !text.isEmpty { run.handler(.hypothesis(text)) }
            end(run, with: .completed)
        } catch {
            guard self.run === run else { return }
            VoiceMuxLog.error(.dictation, "transcribe.failed", ["backend": "cohereNano", "id": id])
            end(run, with: .recognitionFailed)
        }
    }

    func cancel(id: UInt64?) {
        guard let run, id == nil || run.id == id else { return }
        cancelRun()
    }

    /// What Nano hears in 16 kHz mono `samples`. Logs only how long the audio and the work took.
    func transcribe(_ samples: [Float], locale: Locale, id: UInt64) async throws -> String {
        let started = ContinuousClock.now
        let models = try await loadedModels()
        let result = try await pipeline.transcribeLong(
            audio: samples, models: models, language: Self.language(for: locale), transcriptMode: .clean
        )
        VoiceMuxLog.info(.dictation, "transcribed", [
            "backend": "cohereNano", "id": id, "audio_s": samples.count / CohereAsrConfig.sampleRate,
            "elapsed_ms": Int((ContinuousClock.now - started) / .milliseconds(1))
        ])
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loadedModels() async throws -> CoherePipeline.LoadedModels {
        if let models { return models }
        if let loading { return try await loading.value }
        guard let directory = ComposerSpeechModelFiles.directory(for: .cohereNano),
              ComposerSpeechModelFiles.isReady(.cohereNano) else {
            throw CohereAsrError.modelNotFound("Cohere Transcribe Nano isn't downloaded")
        }
        let task = Task {
            try await CoherePipeline.loadModels(
                encoderDir: directory, decoderDir: directory, vocabDir: directory, model: .transcribe2Nano
            )
        }
        loading = task
        defer { loading = nil }
        let loaded = try await task.value
        models = loaded
        return loaded
    }

    /// The locale's language when Nano knows it, else English.
    private static func language(for locale: Locale) -> CohereAsrConfig.Language {
        locale.language.languageCode.flatMap { CohereAsrConfig.Language(rawValue: $0.identifier) } ?? .english
    }

    private func captureStarted(runID: UInt64) {
        guard let run, run.id == runID, !run.isTranscribing else { return }
        run.handler(.started)
    }

    private func publishLevel(_ level: CGFloat, runID: UInt64) {
        guard let run, run.id == runID, !run.isTranscribing else { return }
        run.handler(.audioLevel(level))
    }

    private func captureFailed(runID: UInt64, loss: GhosttyComposerCaptureLoss?) {
        guard let run, run.id == runID, !run.isTranscribing else { return }
        end(run, with: loss.map { .captureLost($0) } ?? .recognitionFailed)
    }

    private func end(_ run: Run, with event: GhosttyComposerDictationBackendEvent) {
        run.handler(event)
        if self.run === run { self.run = nil }
    }

    private func cancelRun() {
        run?.capture.cancel()
        run = nil
    }
}

/// Keeps a dictation's audio as 16 kHz mono samples for a model that hears it all at the end.
final class GhosttyComposerSampleRecorder: GhosttyComposerAudioCaptureConsumer, @unchecked Sendable {
    private static let levelPublishInterval = 0.075
    /// Ten minutes: enough for any dictation, and bounded memory (about 38 MB).
    private static let maxSamples = CohereAsrConfig.sampleRate * 600

    private let onLevel: @Sendable (CGFloat) -> Void
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(CohereAsrConfig.sampleRate), channels: 1,
        interleaved: false
    )
    private var recorded: [Float] = []
    private var isFinished = false
    private var lastLevelPublishTime: CFTimeInterval = 0

    init(onLevel: @escaping @Sendable (CGFloat) -> Void) {
        self.onLevel = onLevel
    }

    var samples: [Float] {
        lock.withLock { recorded }
    }

    func attach(inputFormat: AVAudioFormat) throws -> GhosttyComposerSampleRecorder {
        guard let outputFormat, let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw CohereAsrError.modelNotFound("No 16 kHz audio converter")
        }
        lock.withLock { self.converter = converter }
        return self
    }

    func accept(_ buffer: AVAudioPCMBuffer, at _: AVAudioTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let converter, let outputFormat else { return false }
        let now = CACurrentMediaTime()
        if now - lastLevelPublishTime >= Self.levelPublishInterval {
            lastLevelPublishTime = now
            onLevel(GhosttyComposerAudioLevelMeter.normalizedPeak(for: buffer))
        }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio) + 8))
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return false }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let channel = output.floatChannelData?.pointee else { return false }
        let room = Self.maxSamples - recorded.count
        if room > 0 {
            recorded.append(contentsOf: UnsafeBufferPointer(start: channel, count: min(Int(output.frameLength), room)))
        }
        return true
    }

    func finish() -> Bool {
        lock.withLock { isFinished = true }
        return true
    }

    func cancel() {
        lock.withLock {
            isFinished = true
            recorded = []
        }
    }
}
