@testable import VoiceMux
import XCTest

/// Each composer (the terminal's and the drawer's) has its own dictation backend, but the app keeps one copy of a
/// downloaded model, lent to one dictation at a time.
final class GhosttyDictationModelStoreTests: XCTestCase {
    private final class FakeModel: Sendable {}

    private final class Loads: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var ready = true

        var total: Int { lock.withLock { count } }
        var isReady: Bool {
            get { lock.withLock { ready } }
            set { lock.withLock { ready = newValue } }
        }

        func load() async throws -> FakeModel {
            lock.withLock { count += 1 }
            try await Task.sleep(for: .milliseconds(20))
            return FakeModel()
        }
    }

    private func makeStore(_ loads: Loads) -> GhosttyDictationModelStore<FakeModel> {
        GhosttyDictationModelStore(isReady: { loads.isReady }, load: { try await loads.load() })
    }

    func testTwoComposersShareTheAppsNanoCopy() {
        let terminal = GhosttyComposerDictationBackendFactory.makeDownloaded(.cohereNano)
        let drawer = GhosttyComposerDictationBackendFactory.makeDownloaded(.cohereNano)
        let first = (terminal as? GhosttyComposerRecordedDictationBackend)?.state.store
        let second = (drawer as? GhosttyComposerRecordedDictationBackend)?.state.store
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertTrue(first === GhosttyDictationModels.nano)
    }

    func testTwoComposersShareTheAppsParakeetCopy() {
        let terminal = GhosttyComposerDictationBackendFactory.makeDownloaded(.parakeetRealtime)
        let drawer = GhosttyComposerDictationBackendFactory.makeDownloaded(.parakeetRealtime)
        let first = (terminal as? GhosttyComposerStreamingDictationBackend)?.state.store
        let second = (drawer as? GhosttyComposerStreamingDictationBackend)?.state.store
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertTrue(first === GhosttyDictationModels.parakeet)
    }

    func testAsksAtOnceLoadOneCopy() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        async let first = store.loaded()
        async let second = store.loaded()
        let (one, two) = try await (first, second)
        XCTAssertTrue(one === two)
        XCTAssertEqual(loads.total, 1)
    }

    func testASecondDictationWaitsUntilTheFirstGivesTheModelBack() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        let first = try await store.borrow()
        let second = Task { try await store.borrow() }
        while await store.waitingCount == 0 { await Task.yield() }
        let order = Order()
        let waiter = Task {
            let lease = try await second.value
            order.note("second")
            return lease
        }
        try await Task.sleep(for: .milliseconds(100))
        order.note("first gives back")
        await store.giveBack(first)
        let lease = try await waiter.value
        XCTAssertEqual(order.notes, ["first gives back", "second"])
        XCTAssertTrue(lease.model === first.model)
        XCTAssertEqual(loads.total, 1)
        await store.giveBack(lease)
    }

    func testDictationsWaitingGetTheModelInTheOrderTheyAsked() async throws {
        let store = makeStore(Loads())
        let first = try await store.borrow()
        let order = Order()
        var waiters: [Task<Void, Error>] = []
        for (index, name) in ["second", "third"].enumerated() {
            waiters.append(Task {
                let lease = try await store.borrow()
                order.note(name)
                await store.giveBack(lease)
            })
            // Let this ask join the queue before the next one asks.
            while await store.waitingCount <= index { await Task.yield() }
        }
        await store.giveBack(first)
        for waiter in waiters { try await waiter.value }
        XCTAssertEqual(order.notes, ["second", "third"])
    }

    func testReleaseLetsGoOfTheCopyAndTheNextAskLoadsAgain() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        let before = try await store.loaded()
        await store.release()
        let isLoaded = await store.isLoaded
        XCTAssertFalse(isLoaded)
        let after = try await store.loaded()
        XCTAssertFalse(before === after)
        XCTAssertEqual(loads.total, 2)
    }

    func testADictationKeepsTheModelItHasAcrossARelease() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        let lease = try await store.borrow()
        await store.release()
        XCTAssertNotNil(lease.model)
        await store.giveBack(lease)
        let next = try await store.borrow()
        XCTAssertFalse(next.model === lease.model)
        await store.giveBack(next)
    }

    func testDeletedFilesLetGoOfTheCopyAndAskingIsRefused() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        _ = try await store.loaded()
        loads.isReady = false
        do {
            _ = try await store.borrow()
            XCTFail("borrowed a deleted model")
        } catch {
            XCTAssertEqual(error as? GhosttyDictationModelStoreError, .notReady)
        }
        let isLoaded = await store.isLoaded
        XCTAssertFalse(isLoaded)
        // The refused ask gave its turn back: downloaded again, the next ask gets the new files at once.
        loads.isReady = true
        let lease = try await store.borrow()
        XCTAssertEqual(loads.total, 2)
        await store.giveBack(lease)
    }

    func testALoadUnderWayWhenReleasedIsNotKept() async throws {
        let loads = Loads()
        let store = makeStore(loads)
        let loading = Task { try await store.loaded() }
        // Release only once the load has begun (it takes 20 ms).
        while loads.total == 0 { await Task.yield() }
        await store.release()
        _ = try await loading.value
        let isLoaded = await store.isLoaded
        XCTAssertFalse(isLoaded)
    }

    func testPickingAnotherModelLetsGoOfTheOthers() {
        XCTAssertEqual(GhosttyDictationModels.unpicked(.cohereNano), [.parakeetRealtime])
        XCTAssertEqual(GhosttyDictationModels.unpicked(.parakeetRealtime), [.cohereNano])
        // Apple's, or a model deleted (Settings picks Apple's again): neither copy is kept.
        XCTAssertEqual(GhosttyDictationModels.unpicked(nil), [.cohereNano, .parakeetRealtime])
    }

    func testAModelWithoutFilesIsNotPicked() {
        let suite = "GhosttyDictationModelStoreTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("no defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ComposerSpeechModel.apple.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        XCTAssertNil(GhosttyDictationModels.picked(in: defaults))
        if !ComposerSpeechModelFiles.isReady(.cohereNano) {
            defaults.set(ComposerSpeechModel.cohereNano.rawValue, forKey: ComposerSpeechModel.defaultsKey)
            XCTAssertNil(GhosttyDictationModels.picked(in: defaults))
        }
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []

    var notes: [String] { lock.withLock { list } }

    func note(_ name: String) {
        lock.withLock { list.append(name) }
    }
}
