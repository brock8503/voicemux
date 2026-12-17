import Foundation

/// Hands each dictation to the recogniser Settings' speech model picks: Apple's (`apple`), or a downloaded model
/// (`recorded`) once its files are ready. A dictation stays with the backend it started on, so finishing or
/// cancelling it reaches the right one even if the pick changes meanwhile.
final class GhosttyComposerRoutedDictationBackend: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
    private let apple: any GhosttyComposerDictationBackendProtocol
    private let makeRecorded: @Sendable () -> any GhosttyComposerDictationBackendProtocol
    private let usesRecorded: @Sendable () -> Bool
    private let lock = NSLock()
    /// Made on the first dictation that needs it, so a terminal opened with Apple's picked builds none of it.
    private var recordedBackend: (any GhosttyComposerDictationBackendProtocol)?
    /// Dictations under way, until their backend reports an end (or they are cancelled).
    private var runs: [UInt64: any GhosttyComposerDictationBackendProtocol] = [:]

    init(
        apple: any GhosttyComposerDictationBackendProtocol,
        makeRecorded: @escaping @Sendable () -> any GhosttyComposerDictationBackendProtocol = {
            GhosttyComposerRecordedDictationBackend()
        },
        usesRecorded: @escaping @Sendable () -> Bool = {
            let model = ComposerSpeechModel.current()
            return model.needsDownload && ComposerSpeechModelFiles.isReady(model)
        }
    ) {
        self.apple = apple
        self.makeRecorded = makeRecorded
        self.usesRecorded = usesRecorded
    }

    /// Runs under way, for tests.
    var activeRunCount: Int { lock.withLock { runs.count } }

    private var recorded: any GhosttyComposerDictationBackendProtocol {
        lock.withLock {
            if let recordedBackend { return recordedBackend }
            let made = makeRecorded()
            recordedBackend = made
            return made
        }
    }

    private var current: any GhosttyComposerDictationBackendProtocol {
        usesRecorded() ? recorded : apple
    }

    var requiresSpeechRecognitionAuthorization: Bool {
        current.requiresSpeechRecognitionAuthorization
    }

    func prepare(locale: Locale) {
        current.prepare(locale: locale)
    }

    func start(
        id: UInt64,
        locale: Locale,
        requestedAt: UInt64,
        handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
    ) {
        let backend = current
        lock.withLock { runs[id] = backend }
        backend.start(id: id, locale: locale, requestedAt: requestedAt) { [weak self] event in
            switch event {
            case .completed, .recognitionFailed, .captureLost, .failed:
                self?.lock.withLock { _ = self?.runs.removeValue(forKey: id) }
            case .preparing, .starting, .started, .audioLevel, .hypothesis:
                break
            }
            handler(event)
        }
    }

    func finish(id: UInt64) {
        backend(for: id).finish(id: id)
    }

    func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
        let backend = lock.withLock { runs.removeValue(forKey: id) } ?? current
        backend.cancel(id: id, completion: completion)
    }

    func cancelAll(completion: @escaping @Sendable () -> Void) {
        lock.withLock { runs.removeAll() }
        let recorded = lock.withLock { recordedBackend }
        apple.cancelAll {
            guard let recorded else { return completion() }
            recorded.cancelAll(completion: completion)
        }
    }

    private func backend(for id: UInt64) -> any GhosttyComposerDictationBackendProtocol {
        lock.withLock { runs[id] } ?? current
    }
}

extension GhosttyComposerDictationBackendFactory {
    /// Apple's recogniser: SpeechAnalyzer on iOS 26, SFSpeechRecognizer before.
    static func makeApple() -> any GhosttyComposerDictationBackendProtocol {
        if #available(iOS 26.0, *) {
            return GhosttySpeechAnalyzerComposerDictationBackend()
        }
        return GhosttyLegacyComposerDictationBackend()
    }
}
