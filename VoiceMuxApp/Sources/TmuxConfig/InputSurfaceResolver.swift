import Foundation

/// One item on the toolbar or the composer row, with where it came from.
struct InputSurfaceItem: Identifiable, Equatable {
    enum Origin: Equatable {
        /// The server's tmux options.
        case tmux
        /// This device's settings.
        case device
        /// The built-in default, shown when nothing else gives the toolbar a key.
        case builtIn
    }

    enum Action: Equatable {
        case key(TerminalToolbarKey)
        case alias(TmuxAlias)
        case shortcut(Shortcut)
        case menu(TmuxMenu)
    }

    let id: String
    let label: String
    let symbol: String?
    let origin: Origin
    let action: Action

    /// The item that runs `alias`, the entry at `index` of this menu item, as the toolbar runs any alias item.
    func menuEntryItem(_ alias: TmuxAlias, at index: Int) -> InputSurfaceItem {
        InputSurfaceItem(
            id: "\(id).\(index).\(alias.name)", label: alias.label, symbol: alias.symbol, origin: origin,
            action: .alias(alias)
        )
    }
}

/// Which items the toolbar or the composer row shows for the focused pane (spec section 4, "Toolbar or
/// composer row"):
/// 1. The pane's profile, or `default` when the server has no list for it. This device's additions are the
///    profile's own when the server has a list for it or this device adds items for it, else `default`'s.
/// 2. The base list: the server's list when it defines any list of that kind (an empty one when it has neither
///    the profile nor `default`), otherwise this device's own base list.
/// 3. This device's additions for the profile, then those for every profile (`"*"`).
/// 4. The toolbar is never empty: with nothing from the steps above, it shows the built-in default. The
///    composer row, with nothing from them and no composer list on the server, holds shell history; with a
///    server list that gives the app nothing, it is empty.
enum InputSurfaceResolver {
    static let everyProfile = "*"
    static let defaultProfile = "default"

    static func items(
        kind: TmuxInputSurfaceKind,
        profile: String?,
        config: TmuxVoiceMuxConfig?,
        settings: TerminalSettings,
        shortcuts: [Shortcut]
    ) -> [InputSurfaceItem] {
        let lists = (kind == .toolbar ? config?.toolbars : config?.composers) ?? [:]
        let additions = kind == .toolbar ? settings.toolbarAdditions : settings.composerAdditions
        // The server's list is the app's, else `default`'s. This device's additions are the app's own when the
        // server has a list for it or this device adds anything for it, else `default`'s.
        let listProfile = profile.flatMap { lists[$0] == nil ? nil : $0 } ?? defaultProfile
        let additionsProfile = profile.flatMap { lists[$0] != nil || !(additions[$0] ?? []).isEmpty ? $0 : nil }
            ?? defaultProfile
        var entries: [Entry] = []
        if let config, config.definesAny(kind) {
            let list = lists[listProfile] ?? []
            entries = list.compactMap { item in
                switch item {
                case .key(let key, let label):
                    return Entry(action: .key(key), label: label, origin: .tmux)
                case .reference(let name, let label):
                    if let alias = config.aliases[name] { return Entry(action: .alias(alias), label: label, origin: .tmux) }
                    return config.menus[name].map { Entry(action: .menu($0), label: label, origin: .tmux) }
                }
            }
        } else {
            let base = kind == .toolbar ? settings.toolbarKeys.values.map(DeviceInputItem.key) : settings.composerBase
            entries = base.compactMap { entry(for: $0, shortcuts: shortcuts) }
        }

        for item in (additions[additionsProfile] ?? []) + (additions[everyProfile] ?? []) {
            if let entry = entry(for: item, shortcuts: shortcuts) { entries.append(entry) }
        }

        if kind == .toolbar, entries.isEmpty {
            entries = TerminalToolbarKeys.default.values.map { Entry(action: .key($0), label: nil, origin: .builtIn) }
        }
        // A composer row nobody set holds shell history, so a past command can go into the draft.
        if kind == .composer, entries.isEmpty, config?.definesAny(.composer) != true {
            entries = [Entry(action: .key(.history), label: nil, origin: .builtIn)]
        }
        return entries.enumerated().map { index, entry in entry.item(at: index) }
    }

    /// The profiles Settings lists for `kind`: `default`, then the ones the server's tmux config has a list for,
    /// then any other this device adds items to. Every profile's additions (`"*"`) are Settings' All apps entry.
    static func settingsProfiles(
        kind: TmuxInputSurfaceKind,
        config: TmuxVoiceMuxConfig?,
        settings: TerminalSettings
    ) -> [String] {
        let tmuxLists = (kind == .toolbar ? config?.toolbars : config?.composers) ?? [:]
        let additions = kind == .toolbar ? settings.toolbarAdditions : settings.composerAdditions
        var profiles = [defaultProfile]
        for profile in tmuxLists.keys.sorted() where !profiles.contains(profile) {
            profiles.append(profile)
        }
        for (profile, items) in additions.sorted(by: { $0.key < $1.key })
        where profile != everyProfile && !items.isEmpty && !profiles.contains(profile) {
            profiles.append(profile)
        }
        return profiles
    }

    /// The items the server's tmux config gives `profile`, without this device's: empty when it sets no list of
    /// that kind.
    static func tmuxItems(
        kind: TmuxInputSurfaceKind,
        profile: String,
        config: TmuxVoiceMuxConfig?,
        settings: TerminalSettings
    ) -> [InputSurfaceItem] {
        guard let config, config.definesAny(kind) else { return [] }
        return items(kind: kind, profile: profile, config: config, settings: settings, shortcuts: [])
            .filter { $0.origin == .tmux }
    }

    private struct Entry {
        let action: InputSurfaceItem.Action
        /// The list's own `=label`, which wins over the item's.
        let label: String?
        let origin: InputSurfaceItem.Origin

        func item(at index: Int) -> InputSurfaceItem {
            switch action {
            case .key(let key):
                InputSurfaceItem(
                    id: "key.\(key.rawValue).\(index)", label: label ?? key.toolbarTitle, symbol: nil,
                    origin: origin, action: action
                )
            case .alias(let alias):
                InputSurfaceItem(
                    id: "alias.\(alias.name).\(index)", label: label ?? alias.label, symbol: alias.symbol,
                    origin: origin, action: action
                )
            case .shortcut(let shortcut):
                InputSurfaceItem(
                    id: "shortcut.\(shortcut.id.uuidString).\(index)", label: label ?? shortcut.title, symbol: nil,
                    origin: origin, action: action
                )
            case .menu(let menu):
                InputSurfaceItem(
                    id: "menu.\(menu.name).\(index)", label: label ?? menu.label, symbol: menu.symbol,
                    origin: origin, action: action
                )
            }
        }
    }

    /// A device item; a shortcut that no longer exists is left out.
    private static func entry(for item: DeviceInputItem, shortcuts: [Shortcut]) -> Entry? {
        switch item {
        case .key(let key):
            Entry(action: .key(key), label: nil, origin: .device)
        case .shortcut(let id):
            shortcuts.first { $0.id == id }.map { Entry(action: .shortcut($0), label: nil, origin: .device) }
        }
    }
}
