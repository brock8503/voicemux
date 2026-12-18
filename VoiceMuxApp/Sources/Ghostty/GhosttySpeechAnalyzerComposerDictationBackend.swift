@preconcurrency import AVFoundation
import CoreMedia
import Speech

/// The finalized passages and the live one after them. A result can begin inside audio a final result already
/// covered ("example", then live "ample this"), so a result's words that end within the finalized audio are left
/// out; words without times are kept whole.
struct GhosttyComposerProgressiveTranscript {
    private var finalized = AttributedString()
    private var volatile = AttributedString()
    /// Where the finalized passages' audio ends, once a final result has carried times.
    private var finalizedEnd: CMTime?

    var text: String {
        String((finalized + volatile).characters)
    }

    mutating func apply(_ text: AttributedString, isFinal: Bool) {
        let fresh = Self.words(of: text, endingAfter: finalizedEnd)
        if isFinal {
            finalized += fresh
            volatile = AttributedString()
            if let end = Self.audioEnd(of: text), finalizedEnd.map({ CMTimeCompare(end, $0) > 0 }) ?? true {
                finalizedEnd = end
            }
        } else {
            volatile = fresh
        }
    }

    private static func words(of text: AttributedString, endingAfter end: CMTime?) -> AttributedString {
        guard let end, #available(iOS 26.0, *) else { return text }
        var kept = AttributedString()
        for run in text.runs {
            if let range = run.audioTimeRange, range.end.isNumeric, CMTimeCompare(range.end, end) <= 0 { continue }
            kept += text[run.range]
        }
        return kept
    }

    private static func audioEnd(of text: AttributedString) -> CMTime? {
        guard #available(iOS 26.0, *) else { return nil }
        return text.runs.compactMap(\.audioTimeRange?.end).filter(\.isNumeric).max { CMTimeCompare($0, $1) < 0 }
    }
}

/// The steps of a SpeechAnalyzer dictation start, in order, reported to the controller as they go. The controller's
/// start deadline begins at `.starting`, so that comes only once the analyzer is running: starting it loads the
/// speech model, which on a cold launch can take longer than the deadline, and counts as preparing. The microphone
/// starts alongside the model rather than after it, its audio held for the analyzer, and stops again, its audio
/// dropped, if the analyzer doesn't start. The deadline then covers what is left of the microphone's start.
enum GhosttySpeechAnalyzerStartSequence {
    /// `prepare` returns nil and `startAnalysis` false when the start is no longer wanted; it stops there.
    static func run<Prepared, Capture>(
        isolation: isolated (any Actor)? = #isolation,
        report: (GhosttyComposerDictationBackendEvent) -> Void,
        prepare: () async throws -> Prepared?,
        beginCapture: (Prepared) throws -> Capture,
        startAnalysis: (Prepared) async throws -> Bool,
        awaitCapture: (Capture) async throws -> Void,
        cancelCapture: (Capture) async -> Void
    ) async throws {
        report(.preparing)
        guard let prepared = try await prepare() else { return }
        let capture = try beginCapture(prepared)
        let isAnalyzing: Bool
        do {
            isAnalyzing = try await startAnalysis(prepared)
        } catch {
            await cancelCapture(capture)
            throw error
        }
        guard isAnalyzing else {
            await cancelCapture(capture)
            return
        }
        report(.starting)
        try await awaitCapture(capture)
    }
}

@available(iOS 26.0, *)
final class GhosttySpeechAnalyzerComposerDictationBackend:
    GhosttyComposerDictationBackendProtocol,
    @unchecked Sendable
{
    let requiresSpeechRecognitionAuthorization = false

    private let desiredRunLock = NSLock()
    private var desiredRunID: UInt64?
    private let state = State()

    func prepare(locale: Locale) {
        Task {
            await state.prepare(locale: locale)
        }
    }

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        setDesiredRunID(id)
        Task { [self] in
            await state.start(
                id: id,
                locale: locale,
                requestedAt: requestedAt,
                handler: handler,
                isDesired: { self.isDesiredRun(id) }
            )
        }
    }

    func finish(id: UInt64) {
        Task {
            await state.finish(id: id)
        }
    }

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        clearDesiredRunID(ifMatching: id)
        Task {
            await state.cancel(id: id)
            completion()
        }
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        setDesiredRunID(nil)
        Task {
            await state.cancelAll()
            completion()
        }
    }

    private func setDesiredRunID(_ id: UInt64?) {
        desiredRunLock.lock()
        desiredRunID = id
        desiredRunLock.unlock()
    }

    private func clearDesiredRunID(ifMatching id: UInt64) {
        desiredRunLock.lock()
        if desiredRunID == id {
            desiredRunID = nil
        }
        desiredRunLock.unlock()
    }

    private func isDesiredRun(_ id: UInt64) -> Bool {
        desiredRunLock.lock()
        defer { desiredRunLock.unlock() }
        return desiredRunID == id
    }
}

@available(iOS 26.0, *)
private extension GhosttySpeechAnalyzerComposerDictationBackend {
    actor State {
        typealias EventHandler = @Sendable (GhosttyComposerDictationBackendEvent) -> Void

        private enum RunPhase {
            case starting
            case recording
            case transcribing
        }

        private final class PreparedSession: @unchecked Sendable {
            let locale: Locale
            let transcriber: GhosttyComposerTranscriber
            let analyzer: SpeechAnalyzer
            let analyzerFormat: AVAudioFormat

            init(
                locale: Locale,
                transcriber: GhosttyComposerTranscriber,
                analyzer: SpeechAnalyzer,
                analyzerFormat: AVAudioFormat
            ) {
                self.locale = locale
                self.transcriber = transcriber
                self.analyzer = analyzer
                self.analyzerFormat = analyzerFormat
            }

            /// Prepared for `locale`, with the transcriber Settings' speech model asks for now.
            func serves(_ locale: Locale) -> Bool {
                self.locale.identifier == locale.identifier && transcriber.isCurrent
            }
        }

        private final class Run: @unchecked Sendable {
            let id: UInt64
            let locale: Locale
            let handler: EventHandler
            let analyzer: SpeechAnalyzer
            let transcriber: GhosttyComposerTranscriber
            var phase = RunPhase.starting
            var listening = GhosttySpeechAnalyzerListeningGate()
            var transcript = GhosttyComposerProgressiveTranscript()
            var results = GhosttyDictationResultsTally()
            var captureSession: GhosttyComposerAudioCaptureSession?
            /// The capture's converted buffers, held until the analyzer starts reading them.
            var inputSequence: AsyncStream<AnalyzerInput>?
            /// Where the capture's converted buffers go into the analyzer.
            var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
            var resultsTask: Task<Void, Never>?
            var resultsError: Error?

            init(
                id: UInt64,
                locale: Locale,
                handler: @escaping EventHandler,
                analyzer: SpeechAnalyzer,
                transcriber: GhosttyComposerTranscriber
            ) {
                self.id = id
                self.locale = locale
                self.handler = handler
                self.analyzer = analyzer
                self.transcriber = transcriber
            }
        }

        /// A start's microphone, starting alongside its analyzer.
        private struct PendingCapture {
            let run: Run
            let start: Task<Void, Error>
        }

        private var activeRun: Run?
        private var preparedSession: PreparedSession?
        private var preparationTask: Task<PreparedSession, Error>?
        func prepare(locale: Locale) async {
            guard activeRun == nil else { return }
            let startedAt = GhosttyRuntimeTrace.nowNanos()
            let reused = preparedSession?.serves(locale) == true
            do {
                let prepared = try await preparedSession(for: locale)
                // A session prepared a while ago may have had its model unloaded since: this loads it again, and
                // costs little when it is still loaded.
                if reused { try await prepared.analyzer.prepareToAnalyze(in: prepared.analyzerFormat) }
                VoiceMuxLog.info(.dictation, "prepare.ready", [
                    "backend": "analyzer", "reused": reused, "transcriber": prepared.transcriber.name,
                    "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt),
                ])
                GhosttyRuntimeTrace.perf(
                    "composer.dictation.analyzer.prepare result=ready locale=\(locale.identifier) "
                        + "elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt))"
                )
            } catch {
                VoiceMuxLog.warning(.dictation, "prepare.failed", ["backend": "analyzer", "locale": locale.identifier], error: error)
                GhosttyRuntimeTrace.perf(
                    "composer.dictation.analyzer.prepareFailed locale=\(locale.identifier) "
                        + "error=\(String(describing: error))"
                )
            }
        }

        func start(
            id: UInt64,
            locale: Locale,
            requestedAt: UInt64,
            handler: @escaping EventHandler,
            isDesired: @escaping @Sendable () -> Bool
        ) async {
            await cancelActiveRun()
            guard isDesired() else { return }

            do {
                try await GhosttySpeechAnalyzerStartSequence.run(
                    report: handler,
                    prepare: { () async throws -> PreparedSession? in
                        traceStartup("prepare.begin", id: id, requestedAt: requestedAt)
                        let prepared = try await takePreparedSession(for: locale)
                        traceStartup("analyzer.prepared", id: id, requestedAt: requestedAt)
                        guard isDesired() else {
                            returnPreparedSession(prepared)
                            return nil
                        }
                        return prepared
                    },
                    beginCapture: { prepared in
                        let (inputSequence, inputContinuation) = AsyncStream.makeStream(
                            of: AnalyzerInput.self
                        )
                        let run = Run(
                            id: id,
                            locale: prepared.locale,
                            handler: handler,
                            analyzer: prepared.analyzer,
                            transcriber: prepared.transcriber
                        )
                        run.inputSequence = inputSequence
                        run.inputContinuation = inputContinuation
                        activeRun = run
                        run.resultsTask = makeResultsTask(for: run)

                        traceStartup("capture.begin", id: id, requestedAt: requestedAt)
                        let captureSession = GhosttyComposerAudioCaptureSession()
                        run.captureSession = captureSession
                        let audioLevelHandler: @Sendable (CGFloat) -> Void = { [weak self] level in
                            Task { [weak self] in
                                await self?.publishAudioLevel(level, runID: id)
                            }
                        }
                        let analyzerFormat = prepared.analyzerFormat
                        // Off this actor, so the model loads while the audio session and engine start. Weak, as are
                        // the callbacks it passes on, which only report how the capture went.
                        return PendingCapture(run: run, start: Task { [weak self] in
                            _ = try await captureSession.begin(
                                makeConsumer: { recordingFormat in
                                    try GhosttySpeechAnalyzerAudioProcessor(
                                        inputFormat: recordingFormat,
                                        analyzerFormat: analyzerFormat,
                                        continuation: inputContinuation,
                                        onLevel: audioLevelHandler
                                    )
                                },
                                onStarted: { [weak self] in
                                    Task {
                                        await self?.captureStarted(
                                            runID: id, requestedAt: requestedAt
                                        )
                                    }
                                },
                                onFailure: { [weak self] loss in
                                    Task {
                                        await self?.audioProcessingFailed(runID: id, loss: loss)
                                    }
                                }
                            )
                        })
                    },
                    startAnalysis: { prepared in
                        guard let run = activeRun, let inputSequence = run.inputSequence else { return false }
                        // Loads the speech model: on a cold launch, the slow step.
                        traceStartup("analyzer.start.begin", id: id, requestedAt: requestedAt)
                        try await prepared.analyzer.start(inputSequence: inputSequence, with: run.transcriber.context)
                        traceStartup("analyzer.analysisStarted", id: id, requestedAt: requestedAt)
                        GhosttyDictationStartClock.shared.mark(.analyzerStarted)
                        return activeRun === run && isDesired()
                    },
                    awaitCapture: { capture in
                        let run = capture.run
                        guard activeRun === run else { return }
                        if run.listening.analyzerRunning() { startListening(run, requestedAt: requestedAt) }
                        do {
                            try await capture.start.value
                        } catch {
                            run.inputContinuation?.finish()
                            throw error
                        }
                        traceStartup("capture.started", id: id, requestedAt: requestedAt)
                        guard activeRun === run, isDesired() else { return await cancelActiveRun() }
                        if run.listening.microphoneStarted() { startListening(run, requestedAt: requestedAt) }
                    },
                    cancelCapture: { capture in
                        // Stops the microphone, or keeps it from starting, and drops the audio it held; only this
                        // start's, as a newer start may have taken over while the model loaded.
                        if activeRun === capture.run {
                            await cancelActiveRun()
                        } else {
                            capture.run.captureSession?.cancel()
                            capture.run.inputContinuation?.finish()
                        }
                    }
                )
            } catch {
                VoiceMuxLog.error(.dictation, "start.failed", ["backend": "analyzer", "id": id], error: error)
                await cancelActiveRun()
                handler(.failed(userMessage(for: error)))
            }
        }

        func finish(id: UInt64) async {
            guard let run = activeRun, run.id == id, run.phase == .recording else { return }

            run.phase = .transcribing
            run.results.stopped(at: GhosttyRuntimeTrace.nowNanos())
            let inputFinished = await withCheckedContinuation { continuation in
                run.captureSession?.finish { inputFinished in
                    continuation.resume(returning: inputFinished)
                }
            }
            guard activeRun === run else { return }
            guard inputFinished else {
                run.handler(.recognitionFailed)
                await run.analyzer.cancelAndFinishNow()
                release(run)
                return
            }

            do {
                try await run.analyzer.finalizeAndFinishThroughEndOfInput()
                await run.resultsTask?.value
                guard activeRun === run else { return }
                if let error = run.resultsError {
                    throw error
                }
                run.handler(.completed)
                release(run)
            } catch is CancellationError {
                guard activeRun === run else { return }
                run.handler(.recognitionFailed)
                release(run)
            } catch {
                guard activeRun === run else { return }
                run.handler(.recognitionFailed)
                release(run)
            }
        }

        private func captureStarted(runID: UInt64, requestedAt: UInt64) {
            guard let run = activeRun, run.id == runID, run.phase != .transcribing else { return }
            VoiceMuxLog.info(.dictation, "start.step", [
                "backend": "analyzer", "step": "audio.firstBuffer", "id": runID,
                "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt),
            ])
            GhosttyRuntimeTrace.perf(
                "composer.dictation.startup event=analyzer.firstForwardedAudioBuffer id=\(runID) "
                    + "elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt))"
            )
        }

        /// Once the analyzer is running and the microphone has started.
        private func startListening(_ run: Run, requestedAt: UInt64) {
            run.phase = .recording
            run.results.listening(at: GhosttyRuntimeTrace.nowNanos())
            traceStartup("listening", id: run.id, requestedAt: requestedAt)
            run.handler(.started)
        }

        func cancel(id: UInt64) async {
            guard let run = activeRun, run.id == id else { return }
            let locale = run.locale
            await cancelActiveRun()
            schedulePreparation(locale: locale)
        }

        func cancelAll() async {
            await cancelActiveRun()
            preparationTask?.cancel()
            preparationTask = nil
            if let preparedSession {
                self.preparedSession = nil
                await preparedSession.analyzer.cancelAndFinishNow()
            }
        }

        private func makeResultsTask(for run: Run) -> Task<Void, Never> {
            let transcriber = run.transcriber
            let runID = run.id
            return Task { [weak self] in
                do {
                    try await transcriber.forEachResult { text, isFinal, range in
                        await self?.handle(text: text, isFinal: isFinal, range: range, runID: runID)
                    }
                    await self?.resultsEnded(runID: runID, error: nil)
                } catch {
                    await self?.resultsEnded(runID: runID, error: error)
                }
            }
        }

        private func handle(text: AttributedString, isFinal: Bool, range: CMTimeRange, runID: UInt64) {
            guard let run = activeRun, run.id == runID else { return }

            run.transcript.apply(text, isFinal: isFinal)
            let transcript = run.transcript.text
            run.results.result(text, isFinal: isFinal, range: range, sentCharacters: transcript.count)
            if !transcript.isEmpty {
                run.handler(.hypothesis(transcript))
            }
        }

        private func resultsEnded(runID: UInt64, error: Error?) {
            guard let run = activeRun, run.id == runID else { return }
            run.resultsError = error

            if run.phase == .starting || run.phase == .recording {
                run.handler(.recognitionFailed)
                release(run)
            }
        }

        private func publishAudioLevel(_ level: CGFloat, runID: UInt64) {
            guard let run = activeRun,
                  run.id == runID,
                  run.phase == .starting || run.phase == .recording else {
                return
            }
            run.handler(.audioLevel(level))
        }

        private func audioProcessingFailed(runID: UInt64, loss: GhosttyComposerCaptureLoss?) async {
            // While starting too: the microphone now runs while the model loads.
            guard let run = activeRun,
                  run.id == runID,
                  run.phase == .starting || run.phase == .recording else {
                return
            }
            if let loss {
                run.handler(.captureLost(loss))
            } else {
                VoiceMuxLog.error(.dictation, "capture.failed", ["backend": "analyzer", "id": runID])
                run.handler(.recognitionFailed)
            }
            await cancelActiveRun()
        }

        private func preparedSession(for locale: Locale) async throws -> PreparedSession {
            if let preparedSession,
               preparedSession.serves(locale) {
                return preparedSession
            }

            if let preparationTask {
                do {
                    let prepared = try await preparationTask.value
                    self.preparationTask = nil
                    if prepared.serves(locale) {
                        preparedSession = prepared
                        return prepared
                    }
                } catch {
                    self.preparationTask = nil
                    throw error
                }
            }

            let task = Task {
                try await Self.makePreparedSession(locale: locale)
            }
            preparationTask = task
            do {
                let prepared = try await task.value
                preparationTask = nil
                preparedSession = prepared
                return prepared
            } catch {
                preparationTask = nil
                throw error
            }
        }

        private func takePreparedSession(for locale: Locale) async throws -> PreparedSession {
            let prepared = try await preparedSession(for: locale)
            preparedSession = nil
            return prepared
        }

        private func returnPreparedSession(_ prepared: PreparedSession) {
            guard preparedSession == nil else { return }
            preparedSession = prepared
        }

        private static func makePreparedSession(locale: Locale) async throws -> PreparedSession {
            guard SpeechTranscriber.isAvailable else {
                throw GhosttySpeechAnalyzerError.unavailable
            }
            guard let supportedLocale = await SpeechTranscriber.supportedLocale(
                equivalentTo: locale
            ) else {
                throw GhosttySpeechAnalyzerError.unsupportedLocale
            }

            let transcriber = GhosttyComposerTranscriber.make(
                locale: supportedLocale,
                expectsTerminalWords: ComposerSpeechModel.current().expectsTerminalWords
            )

            if let installationRequest = try await AssetInventory.assetInstallationRequest(
                supporting: [transcriber.module]
            ) {
                try await installationRequest.downloadAndInstall()
            }

            guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber.module]
            ) else {
                throw GhosttySpeechAnalyzerError.unavailableAudioFormat
            }

            let analyzer = SpeechAnalyzer(
                modules: [transcriber.module],
                options: SpeechAnalyzer.Options(
                    priority: .userInitiated,
                    modelRetention: .lingering
                )
            )
            try await analyzer.prepareToAnalyze(in: analyzerFormat)
            return PreparedSession(
                locale: supportedLocale,
                transcriber: transcriber,
                analyzer: analyzer,
                analyzerFormat: analyzerFormat
            )
        }

        private func cancelActiveRun() async {
            guard let run = activeRun else { return }
            activeRun = nil
            run.results.log(id: run.id, end: "cancelled")
            run.captureSession?.cancel()
            run.resultsTask?.cancel()
            await run.analyzer.cancelAndFinishNow()
        }

        private func release(_ run: Run) {
            guard activeRun === run else { return }
            activeRun = nil
            run.results.log(id: run.id, end: "ended")
            run.captureSession?.cancel()
            run.resultsTask?.cancel()
            schedulePreparation(locale: run.locale)
        }

        private func schedulePreparation(locale: Locale) {
            guard preparedSession?.serves(locale) != true,
                  preparationTask == nil else {
                return
            }
            preparationTask = Task {
                try await Self.makePreparedSession(locale: locale)
            }
        }

        private func userMessage(for error: Error) -> String {
            switch error {
            case GhosttySpeechAnalyzerError.unsupportedLocale:
                "Dictation isn’t available for this language."
            case GhosttySpeechAnalyzerError.unavailable:
                "Dictation isn’t available right now."
            default:
                "Couldn’t start dictation. Try again."
            }
        }

        private func traceStartup(
            _ event: String,
            id: UInt64,
            requestedAt: UInt64
        ) {
            VoiceMuxLog.info(.dictation, "start.step", [
                "backend": "analyzer", "step": event, "id": id,
                "elapsed_ms": GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt),
            ])
            guard GhosttyRuntimeTrace.perfEnabled else { return }
            GhosttyRuntimeTrace.perf(
                "composer.dictation.startup event=\(event) id=\(id) "
                    + "elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: requestedAt))"
            )
        }
    }
}

@available(iOS 26.0, *)
final class GhosttySpeechAnalyzerAudioProcessor:
    GhosttyComposerAudioCaptureConsumer,
    @unchecked Sendable
{
    private static let levelPublishInterval = 0.075

    private let converter: AVAudioConverter
    private let analyzerFormat: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: @Sendable (CGFloat) -> Void
    private let lock = NSLock()
    private var lastLevelPublishTime: CFTimeInterval = 0
    private var levelMeter = GhosttyComposerAudioLevelMeter()
    private var isFinished = false
    private var didFail = false
    private var outputCapacity: AVAudioFrameCount = 4_096

    init(
        inputFormat: AVAudioFormat,
        analyzerFormat: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) throws {
        guard let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat) else {
            throw GhosttySpeechAnalyzerError.unavailableAudioFormat
        }
        self.converter = converter
        self.analyzerFormat = analyzerFormat
        self.continuation = continuation
        self.onLevel = onLevel
    }

    func accept(_ buffer: AVAudioPCMBuffer, at _: AVAudioTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }

        let now = CACurrentMediaTime()
        if now - lastLevelPublishTime >= Self.levelPublishInterval {
            lastLevelPublishTime = now
            onLevel(levelMeter.level(for: buffer))
        }

        let ratio = analyzerFormat.sampleRate / buffer.format.sampleRate
        let requiredCapacity = AVAudioFrameCount(
            max(1, ceil(Double(buffer.frameLength) * ratio) + 8)
        )
        outputCapacity = max(outputCapacity, requiredCapacity)
        if !convert(buffer, outputCapacity: requiredCapacity) {
            failProcessing()
            return false
        }
        return true
    }

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return !didFail }
        isFinished = true
        if !flushConverter() {
            didFail = true
        }
        continuation.finish()
        return !didFail
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return }
        isFinished = true
        continuation.finish()
    }

    private func convert(
        _ inputBuffer: AVAudioPCMBuffer,
        outputCapacity: AVAudioFrameCount
    ) -> Bool {
        guard let converted = AVAudioPCMBuffer(
            pcmFormat: analyzerFormat,
            frameCapacity: outputCapacity
        ) else {
            return false
        }

        // The converter calls the input block synchronously, inside convert, so nothing else touches this.
        nonisolated(unsafe) var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        guard conversionError == nil,
              status != .error else {
            return false
        }
        if converted.frameLength > 0 {
            guard inputWasEnqueued(converted) else { return false }
        }
        return true
    }

    private func flushConverter() -> Bool {
        while true {
            guard let converted = AVAudioPCMBuffer(
                pcmFormat: analyzerFormat,
                frameCapacity: outputCapacity
            ) else {
                return false
            }

            var conversionError: NSError?
            let status = converter.convert(
                to: converted,
                error: &conversionError
            ) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if conversionError != nil || status == .error {
                return false
            }
            if converted.frameLength > 0 {
                guard inputWasEnqueued(converted) else { return false }
            }
            if status != .haveData {
                return true
            }
        }
    }

    private func failProcessing() {
        guard !didFail else { return }
        didFail = true
        isFinished = true
        continuation.finish()
    }

    private func inputWasEnqueued(_ buffer: AVAudioPCMBuffer) -> Bool {
        switch continuation.yield(AnalyzerInput(buffer: buffer)) {
        case .enqueued:
            true
        case .dropped, .terminated:
            false
        @unknown default:
            false
        }
    }

}

@available(iOS 26.0, *)
private enum GhosttySpeechAnalyzerError: Error {
    case unavailable
    case unavailableAudioFormat
    case unsupportedLocale
}
