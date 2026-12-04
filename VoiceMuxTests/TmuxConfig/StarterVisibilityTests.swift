import XCTest

@testable import VoiceMux

final class StarterVisibilityTests: XCTestCase {
    private func starters() -> ShortcutStoreSnapshot {
        ShortcutStoreSnapshot(
            installedStarterIDs: Set(StarterShortcuts.all.map(\.id)),
            shortcuts: StarterShortcuts.all.map { $0.makeShortcut() }
        )
    }

    private func hidden(
        _ snapshot: ShortcutStoreSnapshot,
        collections: Bool = true,
        option: Bool? = nil
    ) -> (shortcuts: Set<UUID>, collections: Set<ShortcutCollectionID>) {
        let shortcuts = StarterVisibility.hiddenShortcutIDs(
            snapshot: snapshot, serverDefinesCollections: collections, starterShortcutsOption: option
        )
        return (shortcuts, StarterVisibility.hiddenCollectionIDs(snapshot: snapshot, hiddenShortcutIDs: shortcuts))
    }

    func testUntouchedStartersHiddenWhenServerDefinesCollection() {
        let snapshot = starters()
        let result = hidden(snapshot)
        XCTAssertEqual(result.shortcuts, Set(snapshot.shortcuts.map(\.id)))
        XCTAssertEqual(result.collections, StarterShortcuts.collectionIDs)
        XCTAssertEqual(snapshot.shortcuts.count, StarterShortcuts.all.count, "nothing is deleted")
    }

    func testEditedStarterStaysVisible() {
        var snapshot = starters()
        snapshot.shortcuts[0].title = "Stop"
        let edited = snapshot.shortcuts[0]
        let result = hidden(snapshot)
        XCTAssertFalse(result.shortcuts.contains(edited.id))
        XCTAssertFalse(result.collections.contains(edited.collection))
    }

    func testFavoritedStarterStaysVisible() {
        var snapshot = starters()
        let favorite = snapshot.shortcuts[1]
        snapshot.favoriteIDs = [favorite.id]
        let result = hidden(snapshot)
        XCTAssertFalse(result.shortcuts.contains(favorite.id))
        XCTAssertFalse(result.collections.contains(favorite.collection))
    }

    func testUserShortcutInStarterCollectionKeepsCollection() {
        var snapshot = starters()
        let collection = snapshot.shortcuts[0].collection
        snapshot.shortcuts.append(Shortcut(
            collection: collection, title: "Mine", sequence: .text("mine", submit: false), sortIndex: 99
        ))
        let result = hidden(snapshot)
        XCTAssertFalse(result.collections.contains(collection))
        XCTAssertTrue(result.shortcuts.contains(snapshot.shortcuts[0].id), "its untouched starters still go")
    }

    func testStarterOptionOffHidesWithoutCollections() {
        let snapshot = starters()
        XCTAssertEqual(hidden(snapshot, collections: false, option: false).shortcuts.count, snapshot.shortcuts.count)
        XCTAssertEqual(hidden(snapshot, collections: false, option: true).shortcuts, [])
    }

    func testNoConfigHidesNothing() {
        let result = hidden(starters(), collections: false, option: nil)
        XCTAssertEqual(result.shortcuts, [])
        XCTAssertEqual(result.collections, [])
    }

    func testTmuxFavoriteKeysDecodeFromAnOlderStore() throws {
        var snapshot = starters()
        snapshot.tmuxFavoriteKeys = ["server:compact"]
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(ShortcutStoreSnapshot.self, from: data).tmuxFavoriteKeys, ["server:compact"])

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "tmuxFavoriteKeys")
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(ShortcutStoreSnapshot.self, from: old).tmuxFavoriteKeys, [])
    }
}
