import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings' Toolbar & Composer. For the toolbar or the composer row: this iPhone's own list, used where the
/// server's tmux config sets none of that kind, and each app profile, whose page shows the server's items and what
/// this iPhone adds after them.
struct TerminalInputSurfaceSettingsView: View {
    @Binding var settings: TerminalSettings
    /// The tmux config of the server Settings shows, while it applies.
    let config: TmuxVoiceMuxConfig?
    @ObservedObject var shortcutStore: ShortcutStore
    @State private var kind: TmuxInputSurfaceKind = .toolbar

    private var tmuxSetsKind: Bool { config?.definesAny(kind) == true }

    var body: some View {
        Form {
            Section {
                Picker("Show", selection: $kind) {
                    Text("Toolbar").tag(TmuxInputSurfaceKind.toolbar)
                    Text("Composer").tag(TmuxInputSurfaceKind.composer)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("settings.inputs.kind")
            }
            .homeListRowSurface()

            if !tmuxSetsKind {
                switch kind {
                case .toolbar: toolbarBaseSections
                case .composer: composerBaseSections
                }
            }

            Section {
                ForEach(profiles, id: \.self) { profile in
                    profileLink(profile, title: Self.title(of: profile))
                }
                profileLink(InputSurfaceResolver.everyProfile, title: "All apps")
            } header: {
                VoiceMuxSectionHeader("Apps")
            } footer: {
                Text(
                    tmuxSetsKind
                        ? "This server's tmux config sets the \(kindName) for each app. Add items after its own here."
                        : "Add items for one app, or for all apps, after the list above."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Toolbar & Composer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton().accessibilityIdentifier("settings.toolbar-keys.edit") }
        .accessibilityIdentifier("settings.toolbar-keys.form")
    }

    private var kindName: String { kind == .toolbar ? "toolbar" : "composer row" }

    private var profiles: [String] {
        InputSurfaceResolver.settingsProfiles(kind: kind, config: config, settings: settings)
    }

    private func profileLink(_ profile: String, title: String) -> some View {
        let added = (kind == .toolbar ? settings.toolbarAdditions : settings.composerAdditions)[profile] ?? []
        let tmuxCount = profile == InputSurfaceResolver.everyProfile
            ? 0
            : InputSurfaceResolver.tmuxItems(kind: kind, profile: profile, config: config, settings: settings).count
        return NavigationLink {
            TerminalInputProfileSettingsView(
                kind: kind, profile: profile, title: title, settings: $settings, config: config,
                shortcutStore: shortcutStore
            )
        } label: {
            // An empty value would leave the row with no label for VoiceOver.
            let summary = Self.countSummary(tmux: tmuxCount, added: added.count)
            if summary.isEmpty {
                Text(title)
            } else {
                LabeledContent(title) {
                    Text(summary)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
        }
        .accessibilityIdentifier("settings.inputs.profile.\(TerminalInputProfileSettingsView.identifier(profile))")
    }

    /// An app's profile as a row names it: the default one, for apps with none of their own, in words.
    static func title(of profile: String) -> String {
        profile == InputSurfaceResolver.defaultProfile ? "Default" : profile
    }

    private static func countSummary(tmux: Int, added: Int) -> String {
        [tmux > 0 ? "\(tmux) from tmux" : nil, added > 0 ? "\(added) added" : nil]
            .compactMap(\.self).joined(separator: ", ")
    }

    private var baseHeader: String {
        "This iPhone (used when tmux sets no \(kindName))"
    }

    private var toolbarBaseSections: some View {
        TerminalToolbarKeysSections(settings: $settings, header: baseHeader)
    }

    private var composerBaseSections: some View {
        TerminalComposerRowSections(settings: $settings, shortcutStore: shortcutStore, header: baseHeader)
    }
}

/// One app profile of the toolbar or composer row: the server's tmux items, read-only, then what this iPhone
/// adds after them.
private struct TerminalInputProfileSettingsView: View {
    let kind: TmuxInputSurfaceKind
    /// The profile name, or `"*"` for every app.
    let profile: String
    let title: String
    @Binding var settings: TerminalSettings
    let config: TmuxVoiceMuxConfig?
    @ObservedObject var shortcutStore: ShortcutStore

    /// The profile's part of accessibility identifiers: `all` for every app.
    static func identifier(_ profile: String) -> String {
        profile == InputSurfaceResolver.everyProfile ? "all" : profile
    }

    private var kindID: String { kind == .toolbar ? "toolbar" : "composer" }
    private var identifierPrefix: String { "settings.inputs.\(kindID).\(Self.identifier(profile))" }
    private var isEveryProfile: Bool { profile == InputSurfaceResolver.everyProfile }

    private var tmuxItems: [InputSurfaceItem] {
        guard !isEveryProfile else { return [] }
        return InputSurfaceResolver.tmuxItems(kind: kind, profile: profile, config: config, settings: settings)
    }

    var body: some View {
        Form {
            if !isEveryProfile, config?.definesAny(kind) == true {
                Section {
                    ForEach(Array(tmuxItems.enumerated()), id: \.element.id) { index, item in
                        tmuxItemRow(item)
                            .accessibilityIdentifier("\(identifierPrefix).tmux.\(index)")
                    }
                } header: {
                    VoiceMuxSectionHeader("From tmux")
                } footer: {
                    Text(tmuxFooter)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .homeListRowSurface()
            }

            DeviceInputItemsSection(
                items: additions,
                shortcutStore: shortcutStore,
                header: "Added on this iPhone",
                footer: additionsFooter,
                identifier: identifierPrefix
            )
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    /// An alias opens its detail, with the exact text it sends; a menu lists its aliases.
    @ViewBuilder
    private func tmuxItemRow(_ item: InputSurfaceItem) -> some View {
        switch item.action {
        case .alias(let alias):
            NavigationLink { TmuxAliasDetailView(alias: alias) } label: { TmuxInputItemRow(item: item) }
        case .menu(let menu):
            NavigationLink { TmuxAliasListView(title: menu.label, aliases: menu.aliases) } label: {
                TmuxInputItemRow(item: item)
            }
        case .key, .shortcut:
            TmuxInputItemRow(item: item)
        }
    }

    private var additionsFooter: String {
        if isEveryProfile { return "Added after each app's own items, on every server." }
        // Without a From tmux section above, the list these follow is this iPhone's own.
        guard config?.definesAny(kind) == true else { return "Added after this iPhone's list, on every server." }
        return "Added after the items above, on every server."
    }

    private var tmuxFooter: String {
        let lists = (kind == .toolbar ? config?.toolbars : config?.composers) ?? [:]
        if lists[profile] != nil { return "Set in this server's tmux config." }
        if profile == InputSurfaceResolver.defaultProfile {
            return "tmux sets no default list, so apps without their own list get no tmux items."
        }
        if lists[InputSurfaceResolver.defaultProfile] != nil {
            return "tmux sets no list for \(profile), so its default list applies."
        }
        return "tmux sets no list for \(profile) or default, so none applies."
    }

    private var additions: Binding<[DeviceInputItem]> {
        let keyPath: WritableKeyPath<TerminalSettings, [String: [DeviceInputItem]]> =
            kind == .toolbar ? \.toolbarAdditions : \.composerAdditions
        let profile = profile
        return Binding(
            get: { settings[keyPath: keyPath][profile] ?? [] },
            set: { items in settings[keyPath: keyPath][profile] = items.isEmpty ? nil : items }
        )
    }
}

/// An item of the server's toolbar or composer list: its label and what it is, marked tmux.
private struct TmuxInputItemRow: View {
    let item: InputSurfaceItem

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                    .font(VoiceMuxFont.body)
                Text(kindDescription)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            Spacer(minLength: 0)
            VoiceMuxBadge("tmux")
        }
        .accessibilityElement(children: .combine)
    }

    private var kindDescription: String {
        switch item.action {
        case .key(let key): key.settingsTitle
        case .alias(let alias):
            switch alias.action {
            case .send: "Alias: sends keys"
            case .insert: "Alias: inserts text"
            }
        case .menu(let menu): "Menu of \(menu.aliases.count)"
        case .shortcut(let shortcut): shortcut.title
        }
    }
}

/// This iPhone's items for a toolbar or composer list: built-in keys and its shortcuts, added, reordered and
/// deleted here.
struct DeviceInputItemsSection: View {
    @Binding var items: [DeviceInputItem]
    @ObservedObject var shortcutStore: ShortcutStore
    let header: String
    let footer: String
    /// Prefixes the rows' (`.added.<index>`) and the add button's (`.add`) accessibility identifiers.
    let identifier: String

    var body: some View {
        Section {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(of: item))
                        .font(VoiceMuxFont.body)
                    Text(kindDescription(of: item))
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("\(identifier).added.\(index)")
            }
            .onDelete { items.remove(atOffsets: $0) }
            .onMove { items.move(fromOffsets: $0, toOffset: $1) }

            NavigationLink {
                DeviceInputItemAddView(shortcutStore: shortcutStore) { items.append($0) }
            } label: {
                VoiceMuxAddRowLabel("Add")
            }
            .accessibilityIdentifier("\(identifier).add")
        } header: {
            VoiceMuxSectionHeader(header)
        } footer: {
            Text(footer)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }

    private func title(of item: DeviceInputItem) -> String {
        switch item {
        case .key(let key): key.settingsTitle
        case .shortcut(let id): shortcutStore.snapshot.shortcuts.first { $0.id == id }?.title ?? "Deleted shortcut"
        }
    }

    private func kindDescription(of item: DeviceInputItem) -> String {
        switch item {
        case .key: "Key"
        case .shortcut(let id):
            shortcutStore.snapshot.shortcuts.contains { $0.id == id } ? "Shortcut" : "Not shown until you delete it"
        }
    }
}

/// Every key the toolbar can hold, and this iPhone's shortcuts; choosing one adds it and goes back.
private struct DeviceInputItemAddView: View {
    @ObservedObject var shortcutStore: ShortcutStore
    let add: (DeviceInputItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            keySection("Modifiers", TerminalToolbarKey.modifierKeys)
            keySection("Keys", TerminalToolbarKey.sendingKeys)
            ForEach(shortcutStore.snapshot.orderedCollections) { collection in
                let shortcuts = shortcutStore.snapshot.shortcuts(in: collection.id)
                if !shortcuts.isEmpty {
                    Section(voiceMuxHeader: collection.title) {
                        ForEach(shortcuts) { shortcut in
                            choice(shortcut.title, .shortcut(shortcut.id))
                                .accessibilityIdentifier("settings.inputs.add.shortcut.\(shortcut.id.uuidString)")
                        }
                    }
                    .homeListRowSurface()
                }
            }
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Add")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func keySection(_ title: String, _ keys: [TerminalToolbarKey]) -> some View {
        Section(voiceMuxHeader: title) {
            ForEach(keys, id: \.self) { key in
                choice(key.settingsTitle, .key(key))
                    .accessibilityIdentifier("settings.inputs.add.key.\(key.rawValue)")
            }
        }
        .homeListRowSurface()
    }

    private func choice(_ title: String, _ item: DeviceInputItem) -> some View {
        Button(title) {
            add(item)
            dismiss()
        }
        .foregroundStyle(.primary)
    }
}

/// Every key the toolbar can hold; choosing one adds it to the end and goes back.
struct TerminalToolbarKeyAddView: View {
    let add: (TerminalToolbarKey) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            section("Modifiers", TerminalToolbarKey.modifierKeys)
            section("Keys", TerminalToolbarKey.sendingKeys)
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Add Key")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ keys: [TerminalToolbarKey]) -> some View {
        Section(voiceMuxHeader: title) {
            ForEach(keys, id: \.self) { key in
                Button(key.settingsTitle) {
                    add(key)
                    dismiss()
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("settings.toolbar-keys.add.\(key.rawValue)")
            }
        }
        .homeListRowSurface()
    }
}
