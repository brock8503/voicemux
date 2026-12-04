import Foundation

/// Which built-in starter shortcuts the palette leaves out for a server that brings its own collections, or that
/// turns the starters off with `@voicemux-starter-shortcuts off`. Only starters the user never touched go: an
/// edited or favourited one stays, and so does a starter collection with anything visible left in it. Nothing is
/// deleted from the store, so a server without that config shows them all again.
enum StarterVisibility {
    static func hiddenShortcutIDs(
        snapshot: ShortcutStoreSnapshot,
        serverDefinesCollections: Bool,
        starterShortcutsOption: Bool?
    ) -> Set<UUID> {
        guard serverDefinesCollections || starterShortcutsOption == false else { return [] }
        let definitions = Dictionary(StarterShortcuts.all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let favorites = Set(snapshot.favoriteIDs)
        return Set(snapshot.shortcuts.compactMap { shortcut in
            guard let starterID = shortcut.starterID, let definition = definitions[starterID],
                  shortcut.title == definition.title, shortcut.hint == definition.hint,
                  shortcut.sequence == definition.sequence, !favorites.contains(shortcut.id)
            else { return nil }
            return shortcut.id
        })
    }

    static func hiddenCollectionIDs(
        snapshot: ShortcutStoreSnapshot,
        hiddenShortcutIDs: Set<UUID>
    ) -> Set<ShortcutCollectionID> {
        guard !hiddenShortcutIDs.isEmpty else { return [] }
        return Set(StarterShortcuts.collectionIDs.filter { collection in
            !snapshot.shortcuts.contains {
                $0.collection == collection && !$0.isHidden && !hiddenShortcutIDs.contains($0.id)
            }
        })
    }
}
