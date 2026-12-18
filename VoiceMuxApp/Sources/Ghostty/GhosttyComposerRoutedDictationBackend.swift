import Foundation

/// Hands each dictation to the recogniser Settings' speech model picks: Apple's (`apple`), or a downloaded model's
/// backend once its files are ready. A dictation stays with the backend it started on, so finishing or cancelling it
/// reaches the right one even if the pick changes meanwhile.
final class GhosttyComposerRoutedDictationBackend: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
    private let apple: any GhosttyComposerDictationBackendProtocol
    private let makeDownloaded: @Sendable (ComposerSpeechModel) -> any GhosttyComposerDictationBackendProtocol
    private let downloadedModel: @Sendable () -> ComposerSpeechModel?
    private let lock = NSLock()
    /// Each made on the first dictation that needs it, so a terminal opened with Apple's picked builds none.
    private var downloadedBackends: [ComposerSpeechModel: any GhosttyComposerDictationBackendProtocol] = [:]
    /// Dictations under way, until their backend reports an end (or they are cancelled).
    private var runs: [UInt64: any GhosttyComposerDictationBackendProtocol] = [:]

    init(
        apple: any GhosttyComposerDictationBackendProtocol,
        makeDownloaded: @escaping @Sendable (ComposerSpeechModel) -> any GhosttyComposerDictationBackendProtocol = {
            GhosttyComposerDictationBackendFactory.makeDownloaded($0)
        },
        downloadedModel: @escaping @Sendable () -> ComposerSpeechModel? = {
            let model = ComposerSpeechModel.current()
            return model.needsDownload && ComposerSpeechModelFiles.isReady(model) ? model : nil
        }
    ) {
        self.apple = apple
        self.makeDownloaded = makeDownloaded
        self.downloadedModel = downloadedModel
        // The downloaded models are shared by every composer: let go of one once Settings stops using it.
        _ = GhosttyDictationModels.watchesPick
    }

    /// Runs under way, for tests.
    var activeRunCount: Int { lock.withLock { runs.count } }

    private func downloaded(_ model: ComposerSpeechModel) -> any GhosttyComposerDictationBackendProtocol {
        lock.withLock {
            if let made = downloadedBackends[model] { return made }
            let made = makeDownloaded(model)
            downloadedBackends[model] = made
            return made
        }
    }

    private var current: any GhosttyComposerDictationBackendProtocol {
        downloadedModel().map(downloaded) ?? apple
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
        let made = lock.withLock { Array(downloadedBackends.values) }
        Self.cancelAll([apple] + made, completion: completion)
    }

    /// Cancels each backend's dictations in turn, then calls `completion`.
    private static func cancelAll(
        _ backends: [any GhosttyComposerDictationBackendProtocol],
        completion: @escaping @Sendable () -> Void
    ) {
        guard let first = backends.first else { return completion() }
        first.cancelAll { cancelAll(Array(backends.dropFirst()), completion: completion) }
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

    /// A downloaded model's backend: Parakeet streams its words as you speak; Nano transcribes the recording so
    /// far about once a second while you speak and all of it at Stop.
    static func makeDownloaded(_ model: ComposerSpeechModel) -> any GhosttyComposerDictationBackendProtocol {
        model == .parakeetRealtime
            ? GhosttyComposerStreamingDictationBackend() : GhosttyComposerRecordedDictationBackend()
    }
}
