import Foundation

/// A tab of the shortcut palette: one the device's store keeps (Favorites, a device collection, an app action),
/// or one of the session's server's tmux collections.
enum ShortcutPaletteTab: Hashable, Identifiable {
    case store(ShortcutPaletteTabID)
    case tmux(String)

    var id: String {
        switch self {
        case .store(let tab): tab.id
        case .tmux(let id): "tmux.\(id)"
        }
    }
}

/// What the shortcut palette shows for a session: Favorites, then the server's tmux collections, then the
/// built-in starters this server doesn't hide (`StarterVisibility`), then the device's own collections and the app
/// actions. Favourites of tmux aliases are this device's, kept per server as `"<serverID>:<alias name>"`.
struct ShortcutPaletteSource {
    let snapshot: ShortcutStoreSnapshot
    let tmux: TmuxSessionConfig?

    /// The starters the server's collections, or `@voicemux-starter-shortcuts off`, leave out.
    var hiddenShortcutIDs: Set<UUID> {
        StarterVisibility.hiddenShortcutIDs(
            snapshot: snapshot,
            serverDefinesCollections: !(tmux?.config.collections.isEmpty ?? true),
            starterShortcutsOption: tmux?.config.scalars.starterShortcuts
        )
    }

    var tabs: [ShortcutPaletteTab] {
        let hiddenCollections = StarterVisibility.hiddenCollectionIDs(
            snapshot: snapshot, hiddenShortcutIDs: hiddenShortcutIDs
        )
        let store = snapshot.visiblePaletteTabs.filter { tab in
            guard case .collection(let id) = tab else { return true }
            return !hiddenCollections.contains(id)
        }
        let tmuxTabs = tmuxCollections.map { ShortcutPaletteTab.tmux($0.id) }
        // Favorites first, then the server's collections, then the rest in the store's order.
        return [.store(.favorites)] + tmuxTabs + store.filter { $0 != .favorites }.map { .store($0) }
    }

    /// The server's collections that have an alias to show; one whose items all dropped has no tab.
    var tmuxCollections: [TmuxCollection] {
        (tmux?.config.collections ?? []).filter { !aliases(in: $0).isEmpty }
    }

    func collection(_ id: String) -> TmuxCollection? {
        tmuxCollections.first { $0.id == id }
    }

    /// The collection's aliases, in its order, each once (the palette keys its tiles by name); references to
    /// anything else (a menu, for now) are left out.
    func aliases(in collection: TmuxCollection) -> [TmuxAlias] {
        var seen: Set<String> = []
        return collection.items.compactMap { item in
            guard case .reference(let name, _) = item, seen.insert(name).inserted else { return nil }
            return tmux?.config.aliases[name]
        }
    }

    /// A device collection's shortcuts, less the starters the server hides.
    func shortcuts(in collection: ShortcutCollectionID) -> [Shortcut] {
        let hidden = hiddenShortcutIDs
        return snapshot.visibleShortcuts(in: collection).filter { !hidden.contains($0.id) }
    }

    static func favoriteKey(serverID: UUID, alias: String) -> String {
        "\(serverID.uuidString):\(alias)"
    }

    func isFavorite(_ alias: TmuxAlias) -> Bool {
        guard let tmux else { return false }
        return snapshot.tmuxFavoriteKeys.contains(Self.favoriteKey(serverID: tmux.serverID, alias: alias.name))
    }

    /// The server's favourite aliases, in the order they were favourited; ones it no longer defines are left out.
    var favoriteAliases: [TmuxAlias] {
        guard let tmux else { return [] }
        let prefix = "\(tmux.serverID.uuidString):"
        return snapshot.tmuxFavoriteKeys.compactMap { key in
            guard key.hasPrefix(prefix) else { return nil }
            return tmux.config.aliases[String(key.dropFirst(prefix.count))]
        }
    }

    func title(of tab: ShortcutPaletteTab) -> String {
        switch tab {
        case .store(let tab): snapshot.displayTitle(for: tab)
        case .tmux(let id): collection(id)?.title ?? id
        }
    }
}

extension ShortcutStoreSnapshot {
    /// Adds or removes a favourite tmux alias of a server.
    mutating func setTmuxFavorite(_ favorite: Bool, key: String) {
        tmuxFavoriteKeys.removeAll { $0 == key }
        if favorite { tmuxFavoriteKeys.append(key) }
    }
}

extension ShortcutSequence {
    /// The device shortcut an alias's steps make, when they fit one: text, text then Enter, a control
    /// character, or a key. Longer runs of steps, and an empty one, don't.
    init?(aliasSteps steps: [AliasStep]) {
        if steps.count == 2, case .text(let text) = steps[0], steps[1] == .key(.enter, []) {
            self = .text(text, submit: true)
            return
        }
        guard steps.count == 1 else { return nil }
        switch steps[0] {
        case .text(let text): self = .text(text, submit: false)
        case .control(let character): self = .control(character)
        case .key(let key, let modifiers): self = .key(key, modifiers: modifiers)
        }
    }
}

extension ShortcutStoreSnapshot {
    /// Copies a server's tmux collection to this device as a collection of its own, which can then be edited
    /// like any other. Aliases that fit a device shortcut are copied; the rest (an insert alias, or several
    /// steps) are counted as skipped. With nothing to copy, no collection is made.
    @discardableResult
    mutating func duplicate(_ collection: TmuxCollection, aliases: [TmuxAlias]) -> (added: Int, skipped: Int) {
        let copies = aliases.compactMap { alias -> (TmuxAlias, ShortcutSequence)? in
            guard case .send(let steps) = alias.action, let sequence = ShortcutSequence(aliasSteps: steps) else {
                return nil
            }
            return (alias, sequence)
        }
        guard !copies.isEmpty else { return (0, aliases.count) }
        let id = addCollection(title: collection.title)
        for (index, (alias, sequence)) in copies.enumerated() {
            upsertShortcut(Shortcut(
                collection: id, title: alias.label, hint: alias.hint, sequence: sequence, sortIndex: index
            ))
        }
        return (copies.count, aliases.count - copies.count)
    }
}
