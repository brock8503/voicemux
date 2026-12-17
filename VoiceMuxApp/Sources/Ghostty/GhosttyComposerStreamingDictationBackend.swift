@preconcurrency import AVFoundation
import VoiceMuxSpeechModels

/// Dictation by a downloaded model that hears audio as you speak (Settings' "NVIDIA Parakeet Realtime"). It feeds
/// 16 kHz mono audio to the model in 320 ms steps and shows its words as they come; Stop decodes the last step.
/// The model loads while you speak; audio heard before it is ready waits for it.
final class GhosttyComposerStreamingDictationBackend: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
    let requiresSpeechRecognitionAuthorization = false
    private let state = GhosttyParakeetDictationState()

    func prepare(locale _: Locale) {
        Task { await state.warmUp() }
    }

    func start(
        id: UInt64,
        locale _: Locale,
        requestedAt _: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        Task { await state.start(id: id, handler: handler) }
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

actor GhosttyParakeetDictationState {
    private final class Run {
        let id: UInt64
        let handler: @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        let streamer: GhosttyComposerSampleStreamer
        let capture = GhosttyComposerAudioCaptureSession()
        var feeding: Task<Void, Error>?
        var isFinishing = false

        init(
            id: UInt64,
            handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void,
            streamer: GhosttyComposerSampleStreamer
        ) {
            self.id = id
            self.handler = handler
            self.streamer = streamer
        }
    }

    private var run: Run?
    private var manager: StreamingEouAsrManager?
    private var loading: Task<StreamingEouAsrManager, Error>?

    /// Loads the model ahead of a dictation, if it is downloaded.
    func warmUp() async {
        guard ComposerSpeechModelFiles.isReady(.parakeetRealtime) else { return }
        _ = try? await loadedManager()
    }

    func start(id: UInt64, handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void) async {
        await cancelRun()
        let streamer = GhosttyComposerSampleStreamer { [weak self] level in
            Task { await self?.publishLevel(level, runID: id) }
        }
        let run = Run(id: id, handler: handler, streamer: streamer)
        self.run = run
        VoiceMuxLog.info(.dictation, "start.step", ["backend": "parakeetRealtime", "step": "capture.begin", "id": id])
        run.feeding = Task { try await self.feed(streamer.buffers, runID: id) }
        do {
            _ = try await run.capture.begin(
                makeConsumer: { format in try streamer.attach(inputFormat: format) },
                onStarted: { [weak self] in Task { await self?.captureStarted(runID: id) } },
                onFailure: { [weak self] loss in Task { await self?.captureFailed(runID: id, loss: loss) } }
            )
        } catch {
            guard self.run === run else { return }
            await cancelRun()
            handler(.failed("The microphone couldn’t start. Try again."))
        }
    }

    func finish(id: UInt64) async {
        guard let run, run.id == id, !run.isFinishing else { return }
        run.isFinishing = true
        let inputFinished = await withCheckedContinuation { continuation in
            run.capture.finish { continuation.resume(returning: $0) }
        }
        guard self.run === run else { return }
        guard inputFinished else { return await end(run, with: .recognitionFailed) }
        do {
            try await run.feeding?.value
            let text = try await loadedManager().finish().trimmingCharacters(in: .whitespacesAndNewlines)
            guard self.run === run else { return }
            if !text.isEmpty { run.handler(.hypothesis(text)) }
            await end(run, with: .completed)
        } catch {
            guard self.run === run else { return }
            VoiceMuxLog.error(.dictation, "transcribe.failed", ["backend": "parakeetRealtime", "id": id])
            await end(run, with: .recognitionFailed)
        }
    }

    func cancel(id: UInt64?) async {
        guard let run, id == nil || run.id == id else { return }
        await cancelRun()
    }

    /// What the model hears in 16 kHz mono `samples`, fed as dictation would feed them. For the DEBUG probe.
    func transcribe(_ samples: [Float]) async throws -> String {
        let manager = try await loadedManager()
        await manager.reset()
        let step = 1_600
        for start in stride(from: 0, to: samples.count, by: step) {
            let slice = Array(samples[start ..< min(start + step, samples.count)])
            guard let buffer = GhosttyComposerSampleStreamer.buffer(slice) else { continue }
            _ = try await manager.process(audioBuffer: buffer)
        }
        let text = try await manager.finish()
        await manager.reset()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Feeds the run's audio to the model as it comes, once the model is loaded, showing its words as they change.
    private func feed(_ buffers: AsyncStream<AVAudioPCMBuffer>, runID: UInt64) async throws {
        let manager = try await loadedManager()
        await manager.reset()
        await manager.setPartialCallback { [weak self] text in
            Task { await self?.publishWords(text, runID: runID) }
        }
        // After a pause the model stops decoding until it is re-armed: re-arm it, keeping the words so far, so
        // dictation goes on across pauses.
        await manager.setEouCallback { _ in
            Task { try? await manager.rearm(keepTranscript: true) }
        }
        for await buffer in buffers {
            try Task.checkCancellation()
            _ = try await manager.process(audioBuffer: buffer)
        }
    }

    private func loadedManager() async throws -> StreamingEouAsrManager {
        if let manager { return manager }
        if let loading { return try await loading.value }
        guard let directory = ComposerSpeechModelFiles.directory(for: .parakeetRealtime),
              ComposerSpeechModelFiles.isReady(.parakeetRealtime) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let task = Task {
            let manager = StreamingEouAsrManager(chunkSize: .ms320)
            try await manager.loadModels(from: directory)
            return manager
        }
        loading = task
        defer { loading = nil }
        let loaded = try await task.value
        manager = loaded
        return loaded
    }

    private func publishWords(_ text: String, runID: UInt64) {
        guard let run, run.id == runID, !run.isFinishing else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { run.handler(.hypothesis(words)) }
    }

    private func captureStarted(runID: UInt64) {
        guard let run, run.id == runID, !run.isFinishing else { return }
        run.handler(.started)
    }

    private func publishLevel(_ level: CGFloat, runID: UInt64) {
        guard let run, run.id == runID, !run.isFinishing else { return }
        run.handler(.audioLevel(level))
    }

    private func captureFailed(runID: UInt64, loss: GhosttyComposerCaptureLoss?) async {
        guard let run, run.id == runID, !run.isFinishing else { return }
        await end(run, with: loss.map { .captureLost($0) } ?? .recognitionFailed)
    }

    private func end(_ run: Run, with event: GhosttyComposerDictationBackendEvent) async {
        run.handler(event)
        if self.run === run { self.run = nil }
        await manager?.reset()
    }

    private func cancelRun() async {
        guard let run else { return }
        run.capture.cancel()
        run.feeding?.cancel()
        self.run = nil
        await manager?.reset()
    }
}

/// Hands a dictation's audio on as 16 kHz mono buffers, as it comes, for a model that hears it while you speak.
final class GhosttyComposerSampleStreamer: GhosttyComposerAudioCaptureConsumer, @unchecked Sendable {
    private static let levelPublishInterval = 0.075
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
    )

    let buffers: AsyncStream<AVAudioPCMBuffer>
    private let continuation: AsyncStream<AVAudioPCMBuffer>.Continuation
    private let onLevel: @Sendable (CGFloat) -> Void
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var isFinished = false
    private var lastLevelPublishTime: CFTimeInterval = 0

    init(onLevel: @escaping @Sendable (CGFloat) -> Void) {
        self.onLevel = onLevel
        (buffers, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// `samples` as one 16 kHz mono buffer.
    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let format, let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)
        ), let channel = buffer.floatChannelData?.pointee else { return nil }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    func attach(inputFormat: AVAudioFormat) throws -> GhosttyComposerSampleStreamer {
        guard let format = Self.format, let converter = AVAudioConverter(from: inputFormat, to: format) else {
            throw CocoaError(.featureUnsupported)
        }
        lock.withLock { self.converter = converter }
        return self
    }

    func accept(_ buffer: AVAudioPCMBuffer, at _: AVAudioTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let converter, let format = Self.format else { return false }
        let now = CACurrentMediaTime()
        if now - lastLevelPublishTime >= Self.levelPublishInterval {
            lastLevelPublishTime = now
            onLevel(GhosttyComposerAudioLevelMeter.normalizedPeak(for: buffer))
        }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio) + 8))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return false }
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
        guard status != .error else { return false }
        if output.frameLength > 0 { continuation.yield(output) }
        return true
    }

    func finish() -> Bool {
        lock.withLock { isFinished = true }
        continuation.finish()
        return true
    }

    func cancel() {
        lock.withLock { isFinished = true }
        continuation.finish()
    }
}
