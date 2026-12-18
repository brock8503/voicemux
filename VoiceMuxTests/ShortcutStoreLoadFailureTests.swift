import XCTest
@testable import VoiceMux

/// A shortcuts file that won't load (damaged, or written by a newer build) is kept: the store's defaults never
/// overwrite it, until a load succeeds again.
final class ShortcutStoreLoadFailureTests: XCTestCase {
    @MainActor
    func testAFailedLoadKeepsEditsFromOverwritingTheFile() async throws {
        let repository = FailingLoadShortcutRepository()
        let store = ShortcutStore(repository: repository)
        await store.load()
        XCTAssertNotNil(store.persistenceError)

        store.update { $0.setLastSelectedTab(.collection(.shell)) }
        for _ in 0..<100 where await repository.saveCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let saves = await repository.saveCount
        XCTAssertEqual(saves, 0, "the defaults were saved over a file that didn't load")
        XCTAssertEqual(store.snapshot.lastSelectedTab, .collection(.shell), "the edit didn't apply in memory")
    }

    @MainActor
    func testALoadThatSucceedsLaterLetsSavesThrough() async throws {
        let repository = FailingLoadShortcutRepository()
        let store = ShortcutStore(repository: repository)
        await store.load()
        await repository.stopFailing()
        await store.load()

        store.update { $0.setLastSelectedTab(.collection(.codex)) }
        for _ in 0..<100 where await repository.saveCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let saves = await repository.saveCount
        XCTAssertEqual(saves, 1)
    }
}

private actor FailingLoadShortcutRepository: ShortcutRepository {
    private var fails = true
    private(set) var saveCount = 0

    func stopFailing() { fails = false }

    func loadSnapshot() async throws -> ShortcutStoreSnapshot {
        if fails { throw CocoaError(.fileReadCorruptFile) }
        return ShortcutStoreSnapshot()
    }

    func saveSnapshot(_ snapshot: ShortcutStoreSnapshot) async throws {
        saveCount += 1
    }
}
