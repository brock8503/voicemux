@preconcurrency import AVFoundation
import XCTest
@testable import VoiceMux

/// NVIDIA Parakeet Realtime: its pinned files, its readiness, its own backend, and the audio it is fed.
final class ComposerSpeechModelParakeetTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testTheManifestPinsEveryFileFluidAudioLoads() throws {
        let manifest = try XCTUnwrap(ComposerSpeechModelManifest.of(.parakeetRealtime))
        XCTAssertEqual(manifest.repo, "FluidInference/parakeet-realtime-eou-120m-coreml")
        XCTAssertEqual(manifest.revision.count, 40)
        for required in ComposerSpeechModelFiles.requiredFiles(for: .parakeetRealtime) {
            XCTAssertTrue(
                manifest.files.contains { $0.path == required || $0.path.hasPrefix(required + "/") }, required
            )
        }
        XCTAssertTrue(manifest.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 })
        let megabytes = manifest.files.reduce(0) { $0 + $1.size } / 1_000_000
        XCTAssertEqual(megabytes, 224, "the picker says about 225 MB")
    }

    func testParakeetIsReadyOnlyWithEveryFileAndItsMarker() throws {
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.parakeetRealtime, under: root))
        let directory = try XCTUnwrap(ComposerSpeechModelFiles.directory(for: .parakeetRealtime, under: root))
        XCTAssertNotEqual(directory, ComposerSpeechModelFiles.directory(for: .cohereNano, under: root))
        for name in ComposerSpeechModelFiles.requiredFiles(for: .parakeetRealtime) {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.parakeetRealtime, under: root), "ready before verified")
        let marker = directory.appendingPathComponent(ComposerSpeechModelFiles.verifiedMarker)
        try Data(ComposerSpeechModelManifest.parakeetRealtime.revision.utf8).write(to: marker)
        XCTAssertTrue(ComposerSpeechModelFiles.isReady(.parakeetRealtime, under: root))
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root))
    }

    func testEachDownloadedModelGetsItsOwnBackendAndCancelAllReachesEach() {
        let apple = Counting()
        let made = Made()
        let picked = Picked()
        let router = GhosttyComposerRoutedDictationBackend(
            apple: apple,
            makeDownloaded: { [made] model in made.backend(for: model) },
            downloadedModel: { [picked] in picked.model }
        )
        let locale = Locale(identifier: "en_US")
        picked.model = .parakeetRealtime
        router.start(id: 1, locale: locale, requestedAt: 0) { _ in }
        picked.model = .cohereNano
        router.start(id: 2, locale: locale, requestedAt: 0) { _ in }
        router.finish(id: 1)
        XCTAssertEqual(made.backend(for: .parakeetRealtime).log, ["start 1", "finish 1"])
        XCTAssertEqual(made.backend(for: .cohereNano).log, ["start 2"])
        let done = expectation(description: "cancelled")
        router.cancelAll { done.fulfill() }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(apple.log, ["cancelAll"])
        XCTAssertEqual(made.backend(for: .parakeetRealtime).log.last, "cancelAll")
        XCTAssertEqual(made.backend(for: .cohereNano).log.last, "cancelAll")
    }

    func testTheFactoryStreamsParakeetAndRecordsNano() {
        XCTAssertTrue(
            GhosttyComposerDictationBackendFactory.makeDownloaded(.parakeetRealtime)
                is GhosttyComposerStreamingDictationBackend
        )
        XCTAssertTrue(
            GhosttyComposerDictationBackendFactory.makeDownloaded(.cohereNano)
                is GhosttyComposerRecordedDictationBackend
        )
    }

    func testTheStreamerHandsOn16kHzAudioAndEndsAtFinish() async throws {
        let streamer = GhosttyComposerSampleStreamer { _ in }
        let input = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        _ = try streamer.attach(inputFormat: input)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        XCTAssertTrue(streamer.accept(buffer, at: AVAudioTime(sampleTime: 0, atRate: 48_000)))
        XCTAssertTrue(streamer.finish())
        XCTAssertFalse(streamer.accept(buffer, at: AVAudioTime(sampleTime: 0, atRate: 48_000)), "took audio after")
        var frames: AVAudioFrameCount = 0
        for await output in streamer.buffers {
            XCTAssertEqual(output.format.sampleRate, 16_000)
            frames += output.frameLength
        }
        XCTAssertGreaterThan(frames, 0)
        XCTAssertLessThanOrEqual(frames, 1_600)
    }

    func testASampleBufferHoldsTheSamples() throws {
        XCTAssertNil(GhosttyComposerSampleStreamer.buffer([]))
        let buffer = try XCTUnwrap(GhosttyComposerSampleStreamer.buffer([0.25, -0.5]))
        XCTAssertEqual(buffer.frameLength, 2)
        XCTAssertEqual(buffer.floatChannelData?.pointee[1], -0.5)
    }

    private final class Picked: @unchecked Sendable {
        var model: ComposerSpeechModel?
    }

    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var backends: [ComposerSpeechModel: Counting] = [:]

        func backend(for model: ComposerSpeechModel) -> Counting {
            lock.withLock {
                if let backend = backends[model] { return backend }
                let backend = Counting()
                backends[model] = backend
                return backend
            }
        }
    }

    private final class Counting: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
        let requiresSpeechRecognitionAuthorization = false
        private let lock = NSLock()
        private var calls: [String] = []
        var log: [String] { lock.withLock { calls } }
        private func note(_ call: String) { lock.withLock { calls.append(call) } }

        func prepare(locale _: Locale) { note("prepare") }
        func start(
            id: UInt64, locale _: Locale, requestedAt _: UInt64,
            handler _: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        ) { note("start \(id)") }
        func finish(id: UInt64) { note("finish \(id)") }
        func cancel(id: UInt64, completion: @escaping @Sendable () -> Void) {
            note("cancel \(id)")
            completion()
        }
        func cancelAll(completion: @escaping @Sendable () -> Void) {
            note("cancelAll")
            completion()
        }
    }
}
