import Foundation
import VoiceMuxSpeechModels

enum GhosttyDictationModelStoreError: Error, Equatable {
    /// The model's files aren't downloaded, or were deleted.
    case notReady
}

/// One loaded copy of a downloaded speech model for the whole app, lent to one dictation at a time. Each composer
/// (the terminal's and the drawer's) has its own dictation backend; without this each loaded its own copy, about
/// 83 MB more for Nano. A dictation borrows the model and gives it back when done; another that asks meanwhile
/// waits its turn, in the order asked, so two never use it at once.
actor GhosttyDictationModelStore<Model: Sendable> {
    struct Lease: Sendable {
        let model: Model
        fileprivate let token: UInt64
    }

    private let isReady: @Sendable () -> Bool
    private let load: @Sendable () async throws -> Model
    private var model: Model?
    private var loading: Task<Model, Error>?
    /// Bumped by `release()`, so a load already under way isn't kept.
    private var generation: UInt64 = 0
    private var holder: UInt64?
    private var lastToken: UInt64 = 0
    private var waiting: [(token: UInt64, resume: CheckedContinuation<Void, Never>)] = []

    init(isReady: @escaping @Sendable () -> Bool, load: @escaping @Sendable () async throws -> Model) {
        self.isReady = isReady
        self.load = load
    }

    /// Whether a copy is kept, for tests.
    var isLoaded: Bool { model != nil }

    /// How many asks wait for the model, for tests.
    var waitingCount: Int { waiting.count }

    /// The model, loaded if it wasn't, without borrowing it: to load it ahead of a dictation.
    func loaded() async throws -> Model {
        guard isReady() else {
            release()
            throw GhosttyDictationModelStoreError.notReady
        }
        if let model { return model }
        if let loading { return try await loading.value }
        let generation = generation
        let task = Task { try await load() }
        loading = task
        defer { if self.generation == generation { loading = nil } }
        let loaded = try await task.value
        if self.generation == generation { model = loaded }
        return loaded
    }

    /// Waits until no other dictation has the model, then lends it, loaded. Give it back with `giveBack(_:)`.
    func borrow() async throws -> Lease {
        lastToken &+= 1
        let token = lastToken
        if holder == nil {
            holder = token
        } else {
            // `giveBack` makes this the holder before resuming it.
            await withCheckedContinuation { waiting.append((token, $0)) }
        }
        do {
            return Lease(model: try await loaded(), token: token)
        } catch {
            giveBack(token)
            throw error
        }
    }

    func giveBack(_ lease: Lease) {
        giveBack(lease.token)
    }

    /// Lets go of the kept copy: the next ask loads the model again. A dictation that has it keeps it until done.
    func release() {
        model = nil
        loading = nil
        generation &+= 1
    }

    private func giveBack(_ token: UInt64) {
        guard holder == token else { return }
        guard !waiting.isEmpty else {
            holder = nil
            return
        }
        let next = waiting.removeFirst()
        holder = next.token
        next.resume.resume()
    }
}

/// The app's one copy of each downloaded dictation model.
enum GhosttyDictationModels {
    static let nano = GhosttyDictationModelStore<CoherePipeline.LoadedModels>(
        isReady: { ComposerSpeechModelFiles.isReady(.cohereNano) },
        load: {
            guard let directory = ComposerSpeechModelFiles.directory(for: .cohereNano) else {
                throw GhosttyDictationModelStoreError.notReady
            }
            return try await CoherePipeline.loadModels(
                encoderDir: directory, decoderDir: directory, vocabDir: directory, model: .transcribe2Nano
            )
        }
    )

    static let parakeet = GhosttyDictationModelStore<StreamingEouAsrManager>(
        isReady: { ComposerSpeechModelFiles.isReady(.parakeetRealtime) },
        load: {
            guard let directory = ComposerSpeechModelFiles.directory(for: .parakeetRealtime) else {
                throw GhosttyDictationModelStoreError.notReady
            }
            let manager = StreamingEouAsrManager(chunkSize: .ms320)
            try await manager.loadModels(from: directory)
            return manager
        }
    )

    /// Lets go of each model dictation no longer uses: one not picked in Settings, or whose files are gone.
    static func releaseUnpicked(_ picked: ComposerSpeechModel?) {
        let models = unpicked(picked)
        if models.contains(.cohereNano) { Task { await nano.release() } }
        if models.contains(.parakeetRealtime) { Task { await parakeet.release() } }
    }

    /// The shared models dictation doesn't use when `picked` is the downloaded model it uses, if any.
    static func unpicked(_ picked: ComposerSpeechModel?) -> [ComposerSpeechModel] {
        [.cohereNano, .parakeetRealtime].filter { $0 != picked }
    }

    /// The downloaded model dictation uses now, if any.
    static func picked(in defaults: UserDefaults = .standard) -> ComposerSpeechModel? {
        let model = ComposerSpeechModel.current(in: defaults)
        return model.needsDownload && ComposerSpeechModelFiles.isReady(model) ? model : nil
    }

    /// Releases a model as soon as Settings picks another or deletes it (which also picks Apple's again), not only
    /// at the next dictation. Started by the first dictation backend made. Any change to the app's defaults posts,
    /// often on the main thread, so the file check runs off it.
    static let watchesPick: Void = {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in
            Task.detached(priority: .utility) { releaseUnpicked(picked()) }
        }
    }()
}
