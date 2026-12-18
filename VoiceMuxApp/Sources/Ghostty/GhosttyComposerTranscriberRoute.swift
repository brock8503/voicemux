import CoreMedia
import Speech

/// One dictation's transcriber, whichever route made it.
@available(iOS 26.0, *)
enum GhosttyComposerTranscriber: @unchecked Sendable {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    static func make(locale: Locale, expectsTerminalWords: Bool) -> GhosttyComposerTranscriber {
        guard expectsTerminalWords else {
            return .speech(SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults],
                attributeOptions: [.audioTimeRange]
            ))
        }
        return .dictation(DictationTranscriber(
            locale: locale,
            contentHints: [.shortForm],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: [.audioTimeRange]
        ))
    }

    var module: any SpeechModule {
        switch self {
        case .speech(let transcriber): transcriber
        case .dictation(let transcriber): transcriber
        }
    }

    var name: String {
        switch self {
        case .speech: "speech"
        case .dictation: "dictation"
        }
    }

    /// Whether this is the transcriber Settings' speech model asks for now: a prepared one that isn't is made again.
    var isCurrent: Bool {
        if case .dictation = self { return ComposerSpeechModel.current().expectsTerminalWords }
        return !ComposerSpeechModel.current().expectsTerminalWords
    }

    /// The words to expect (`ComposerDictationWords`), for a DictationTranscriber; nil for SpeechTranscriber,
    /// which ignores them.
    var context: AnalysisContext? {
        let words = ComposerDictationWords.current
        guard case .dictation = self, !words.isEmpty else { return nil }
        let context = AnalysisContext()
        context.contextualStrings[.general] = words
        return context
    }

    /// Each result's text, whether it is final and the audio it covers, until the analyzer finishes.
    func forEachResult(_ body: (AttributedString, Bool, CMTimeRange) async -> Void) async throws {
        switch self {
        case .speech(let transcriber):
            for try await result in transcriber.results { await body(result.text, result.isFinal, result.range) }
        case .dictation(let transcriber):
            for try await result in transcriber.results { await body(result.text, result.isFinal, result.range) }
        }
    }
}

@available(iOS 26.0, *)
extension SpeechAnalyzer {
    /// Sets the words to expect, when there are any, then reads the input. Setting them before the start applies
    /// them from the first word; the analyzer's start span (`analyzer.start.begin` to `analyzer.analysisStarted`)
    /// includes it.
    func start(inputSequence: AsyncStream<AnalyzerInput>, with context: AnalysisContext?) async throws {
        if let context { try await setContext(context) }
        try await start(inputSequence: inputSequence)
    }
}

extension SFSpeechAudioBufferRecognitionRequest {
    /// The task hint, and the words to expect (`contextualStrings`), which bias recognition toward them.
    func hint(_ taskHint: SFSpeechRecognitionTaskHint, expecting words: [String]) {
        self.taskHint = taskHint
        contextualStrings = words
    }
}
