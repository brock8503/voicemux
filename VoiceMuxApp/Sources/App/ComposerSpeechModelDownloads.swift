import Combine
import VoiceMuxSpeechModels
import Foundation

/// The downloadable speech models' files: fetched from Hugging Face when the user picks one, kept in Application
/// Support (not backed up), and deleted from Settings. Dictation reads `directory(for:)` and uses Apple's
/// recogniser until a model is ready.
@MainActor
final class ComposerSpeechModelDownloads: ObservableObject {
    enum Status: Equatable {
        case absent
        /// Fraction done, 0 to 1.
        case downloading(Double)
        case ready
        case failed

        var isDownloading: Bool {
            if case .downloading = self { return true }
            return false
        }
    }

    static let shared = ComposerSpeechModelDownloads()

    @Published private(set) var statuses: [ComposerSpeechModel: Status] = [:]
    private var tasks: [ComposerSpeechModel: Task<Void, Never>] = [:]
    private let root: URL
    private let defaults: UserDefaults

    init(root: URL = ComposerSpeechModelFiles.root, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        for model in ComposerSpeechModel.allCases where model.needsDownload {
            statuses[model] = Self.startingStatus(of: model, under: root, defaults: defaults)
        }
    }

    /// A download the app was quit during comes back as one that didn't finish: the pick, or part of its files,
    /// is left with no model, so Settings offers Download Again and Delete rather than a tick dictation can't use.
    private static func startingStatus(
        of model: ComposerSpeechModel, under root: URL, defaults: UserDefaults
    ) -> Status {
        if ComposerSpeechModelFiles.isReady(model, under: root) { return .ready }
        let hasPart = ComposerSpeechModelFiles.directory(for: model, under: root)
            .map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return hasPart || ComposerSpeechModel.current(in: defaults) == model ? .failed : .absent
    }

    func status(of model: ComposerSpeechModel) -> Status {
        model.needsDownload ? statuses[model] ?? .absent : .ready
    }

    /// Starts the download unless the model is ready or already downloading.
    func download(_ model: ComposerSpeechModel) {
        guard model.needsDownload, let repo = ComposerSpeechModelFiles.repo(for: model),
              let manifest = ComposerSpeechModelManifest.of(model) else { return }
        switch status(of: model) {
        case .ready, .downloading: return
        case .absent, .failed: break
        }
        statuses[model] = .downloading(0)
        VoiceMuxLog.info(.settings, "speechModel.download.begin", ["model": model.rawValue])
        let root = root
        // Strong: the store is app-wide (`shared`) and outlives any download.
        tasks[model] = Task { [self] in
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try ComposerSpeechModelFiles.excludeFromBackup(root)
                // The files at the reviewed commit, never whatever the repo's main branch holds now.
                ModelRegistry.revisionOverrides[manifest.repo] = manifest.revision
                try await ModelHub.download(repo, to: root) { progress in
                    Task { @MainActor in self.progressed(model, progress.fractionCompleted) }
                }
                let verified = await ComposerSpeechModelFiles.verify(model, under: root)
                finished(model, ready: verified)
            } catch {
                finished(model, ready: false)
            }
        }
    }

    /// Stops a download and removes what it fetched, or removes a ready model. Dictation goes back to Apple's.
    func delete(_ model: ComposerSpeechModel) {
        tasks[model]?.cancel()
        tasks[model] = nil
        if let directory = ComposerSpeechModelFiles.directory(for: model, under: root) {
            try? FileManager.default.removeItem(at: directory)
        }
        statuses[model] = .absent
        // A pick with no files would only fall back to Apple's: say so in Settings too.
        if ComposerSpeechModel.current(in: defaults) == model {
            defaults.set(ComposerSpeechModel.apple.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        }
        VoiceMuxLog.info(.settings, "speechModel.deleted", ["model": model.rawValue])
    }

    private func progressed(_ model: ComposerSpeechModel, _ fraction: Double) {
        guard case .downloading = statuses[model] else { return }
        statuses[model] = .downloading(min(max(fraction, 0), 1))
    }

    private func finished(_ model: ComposerSpeechModel, ready: Bool) {
        tasks[model] = nil
        guard case .downloading = statuses[model] else { return }
        statuses[model] = ready ? .ready : .failed
        VoiceMuxLog.info(.settings, "speechModel.download.end", ["model": model.rawValue, "ready": ready])
    }
}

/// Where each downloadable model's files live. Not main-actor bound: dictation reads it off the main thread.
enum ComposerSpeechModelFiles {
    static var root: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("SpeechModels", isDirectory: true)
    }

    static func repo(for model: ComposerSpeechModel) -> Repo? {
        switch model {
        case .cohereNano: .cohereTranscribe2NanoCoreml
        case .parakeetRealtime: .parakeetEou320
        case .apple, .appleWithWords: nil
        }
    }

    /// The folder FluidAudio downloads `model` into: encoder, decoder and vocabulary together. For Parakeet that is
    /// the 320 ms variant's folder: its words come every 320 ms, at about 5.7% word error rate against 8 to 9% for
    /// the 160 ms one (FluidAudio's LibriSpeech figures).
    static func directory(for model: ComposerSpeechModel, under root: URL = root) -> URL? {
        repo(for: model).map { root.appendingPathComponent($0.folderName, isDirectory: true) }
    }

    /// Whether the files dictation loads are all there and passed `verify`: FluidAudio's default set for Nano,
    /// about 590 MB (the INT8 v3 encoder, the v4 decoder, the alignment head and the vocabularies). The smaller
    /// "base" set's v3 decoder computes wrongly on some Neural Engines (FluidAudio #1242).
    static func isReady(_ model: ComposerSpeechModel, under root: URL = root) -> Bool {
        guard let directory = directory(for: model, under: root) else { return !model.needsDownload }
        guard let manifest = ComposerSpeechModelManifest.of(model),
              let marker = try? String(contentsOf: directory.appendingPathComponent(verifiedMarker), encoding: .utf8),
              marker == manifest.revision else { return false }
        return requiredFiles(for: model).allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    /// Written once a download matched its manifest, holding the commit it matched.
    static let verifiedMarker = ".voicemux-verified"

    /// Checks a download against its manifest (sizes and SHA-256) and marks it verified. On a mismatch it removes
    /// the download, so a changed or cut-off model is never loaded.
    static func verify(_ model: ComposerSpeechModel, under root: URL = root) async -> Bool {
        guard let manifest = ComposerSpeechModelManifest.of(model),
              let directory = directory(for: model, under: root) else { return false }
        let matches = await Task.detached(priority: .utility) { manifest.matches(directory) }.value
        let marker = directory.appendingPathComponent(verifiedMarker)
        guard matches, (try? Data(manifest.revision.utf8).write(to: marker, options: .atomic)) != nil else {
            try? FileManager.default.removeItem(at: directory)
            VoiceMuxLog.error(.settings, "speechModel.verify.failed", ["model": model.rawValue])
            return false
        }
        return true
    }

    /// The files and model folders `model` needs.
    static func requiredFiles(for model: ComposerSpeechModel) -> [String] {
        switch model {
        case .cohereNano: ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps.sorted()
        case .parakeetRealtime: ModelNames.ParakeetEOU.requiredModels.sorted()
        case .apple, .appleWithWords: []
        }
    }

    static func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = url
        try url.setResourceValues(values)
    }
}
