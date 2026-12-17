import XCTest
@testable import VoiceMux

/// Settings' speech model picks the recogniser per dictation; a dictation stays with the one it started on.
final class RoutedDictationBackendTests: XCTestCase {
    private final class Recording: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
        let requiresSpeechRecognitionAuthorization: Bool
        private let lock = NSLock()
        private var calls: [String] = []
        var log: [String] { lock.withLock { calls } }

        init(requiresSpeech: Bool) { requiresSpeechRecognitionAuthorization = requiresSpeech }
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

    private final class Pick: @unchecked Sendable {
        var recorded = false
    }

    private let apple = Recording(requiresSpeech: true)
    private let recorded = Recording(requiresSpeech: false)
    private let pick = Pick()

    private func makeRouter() -> GhosttyComposerRoutedDictationBackend {
        GhosttyComposerRoutedDictationBackend(
            apple: apple, makeDownloaded: { [recorded] _ in recorded },
            downloadedModel: { [pick] in pick.recorded ? .cohereNano : nil }
        )
    }

    func testDictationGoesToApplesUnlessADownloadedModelIsPicked() {
        let router = makeRouter()
        XCTAssertTrue(router.requiresSpeechRecognitionAuthorization)
        router.start(id: 1, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        pick.recorded = true
        XCTAssertFalse(router.requiresSpeechRecognitionAuthorization)
        router.start(id: 2, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        XCTAssertEqual(apple.log, ["start 1"])
        XCTAssertEqual(recorded.log, ["start 2"])
    }

    func testFinishAndCancelReachTheBackendTheDictationStartedOn() {
        let router = makeRouter()
        router.start(id: 1, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        pick.recorded = true
        router.finish(id: 1)
        router.cancel(id: 1) {}
        XCTAssertEqual(apple.log, ["start 1", "finish 1", "cancel 1"])
        XCTAssertEqual(recorded.log, [])
    }

    func testCancelAllReachesBoth() {
        let router = makeRouter()
        pick.recorded = true
        router.prepare(locale: Locale(identifier: "en_US"))
        let done = expectation(description: "cancelled")
        router.cancelAll { done.fulfill() }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(apple.log, ["cancelAll"])
        XCTAssertEqual(recorded.log, ["prepare", "cancelAll"])
    }

    func testTheRecordedBackendIsMadeOnlyWhenADictationNeedsIt() {
        let made = Pick()
        let router = GhosttyComposerRoutedDictationBackend(
            apple: apple, makeDownloaded: { [recorded, made] _ in
                made.recorded = true
                return recorded
            }, downloadedModel: { [pick] in pick.recorded ? .cohereNano : nil }
        )
        router.prepare(locale: Locale(identifier: "en_US"))
        router.start(id: 1, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        let done = expectation(description: "cancelled")
        router.cancelAll { done.fulfill() }
        wait(for: [done], timeout: 1)
        XCTAssertFalse(made.recorded, "made the recorded backend with Apple's picked")
        pick.recorded = true
        router.start(id: 2, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        XCTAssertTrue(made.recorded)
    }

    func testAFinishedRunIsForgotten() {
        let ending = Ending()
        let router = GhosttyComposerRoutedDictationBackend(apple: ending, downloadedModel: { nil })
        router.start(id: 1, locale: Locale(identifier: "en_US"), requestedAt: 0) { _ in }
        XCTAssertEqual(router.activeRunCount, 1)
        ending.send(.hypothesis("words"))
        XCTAssertEqual(router.activeRunCount, 1)
        ending.send(.completed)
        XCTAssertEqual(router.activeRunCount, 0)
    }

    /// A backend that hands its events back to the test.
    private final class Ending: GhosttyComposerDictationBackendProtocol, @unchecked Sendable {
        let requiresSpeechRecognitionAuthorization = false
        private var handler: (@Sendable (GhosttyComposerDictationBackendEvent) -> Void)?
        func send(_ event: GhosttyComposerDictationBackendEvent) { handler?(event) }
        func prepare(locale _: Locale) {}
        func start(
            id _: UInt64, locale _: Locale, requestedAt _: UInt64,
            handler: @escaping @Sendable (GhosttyComposerDictationBackendEvent) -> Void
        ) { self.handler = handler }
        func finish(id _: UInt64) {}
        func cancel(id _: UInt64, completion: @escaping @Sendable () -> Void) { completion() }
        func cancelAll(completion: @escaping @Sendable () -> Void) { completion() }
    }
}
