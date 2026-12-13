import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ShortcutsSettingsSheet: View {
    @ObservedObject var store: ShortcutStore
    /// The session's server's tmux config, whose collections show read-only.
    var tmux: TmuxSessionConfig? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ShortcutsSettingsView(
                store: store,
                tmux: tmux,
                onDismiss: { dismiss() }
            )
        }
    }
}

struct ShortcutsSettingsView: View {
    @ObservedObject var store: ShortcutStore
    var tmux: TmuxSessionConfig?
    var onDismiss: (() -> Void)?

    @State private var editorRequest: ShortcutEditorRequest?
    /// What the last Duplicate to iPhone copied, said under the tmux collections.
    @State private var duplicateNote: String?
    @State private var collectionEditorRequest: ShortcutCollectionEditorRequest?
    @State private var editMode: EditMode = .inactive

    init(
        store: ShortcutStore,
        tmux: TmuxSessionConfig? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.store = store
        self.tmux = tmux
        self.onDismiss = onDismiss
    }

    private var source: ShortcutPaletteSource {
        ShortcutPaletteSource(snapshot: store.snapshot, tmux: tmux)
    }

    var body: some View {
        List {
            if !source.allTmuxCollections.isEmpty {
                tmuxSection
            }

            Section {
                ForEach(store.snapshot.orderedCollections) { collection in
                    collectionRow(collection)
                        .shortcutSettingsListRowSurface()
                }
                .onDelete { indexSet in
                    let collections = store.snapshot.orderedCollections
                    let collectionIDs = indexSet.map { collections[$0].id }
                    store.update { snapshot in
                        for id in collectionIDs {
                            snapshot.deleteCollection(id: id)
                        }
                    }
                }
                .onMove { source, destination in
                    store.update { $0.moveCollections(from: source, to: destination) }
                }
                // Away while reordering, so a drag past the last row still moves it to the end.
                if !editMode.isEditing {
                    Button { collectionEditorRequest = .new(snapshot: store.snapshot) } label: {
                        VoiceMuxAddRowLabel("Add Collection")
                    }
                    .accessibilityIdentifier("shortcuts.collections.add").shortcutSettingsListRowSurface()
                }
            } header: {
                VoiceMuxSectionHeader("Collections")
            }

            if store.snapshot.hasMissingStarterCollections {
                Section {
                    Button {
                        store.update {
                            $0.restoreMissingStarterCollections(
                                StarterShortcuts.collections,
                                starters: StarterShortcuts.all
                            )
                        }
                    } label: {
                        ResetToDefaultsLabel(title: "Restore Default Collections")
                    }
                    .shortcutSettingsListRowSurface()
                }
            }
        }
        .navigationTitle("Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .voicemuxAppGroupedScrollBackground()
        .toolbar {
            if let onDismiss {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close Shortcuts")
                }
            }

            ToolbarItem(placement: .primaryAction) {
                EditButton()
            }
        }
        .environment(\.editMode, $editMode)
        .sheet(item: $collectionEditorRequest) { request in
            ShortcutCollectionEditorSheet(request: request) { collection in
                store.update { $0.upsertCollection(collection) }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .voicemuxSheetPresentationBackground()
        }
        .sheet(item: $editorRequest) { request in
            ShortcutEditorSheet(request: request) { shortcut, favorite in
                store.update {
                    $0.upsertShortcut(shortcut)
                    if favorite {
                        $0.setFavorite(true, shortcutID: shortcut.id)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .voicemuxSheetPresentationBackground()
        }
    }

    /// The server's collections, which only its tmux config changes; each can be copied to this device to edit.
    private var tmuxSection: some View {
        Section {
            ForEach(source.allTmuxCollections, id: \.id) { collection in
                let aliases = source.allAliases(in: collection)
                let hidden = source.hiddenAliasNames
                // Opens the collection's aliases, each with exactly what it sends and Hide / Show from the palette.
                // The borderless button acts alone.
                NavigationLink {
                    TmuxCollectionAliasList(store: store, tmux: tmux, collection: collection)
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(collection.title)
                                .font(VoiceMuxFont.body)
                            Text(Self.aliasCount(
                                total: aliases.count,
                                hidden: aliases.filter { hidden.contains($0.name) }.count
                            ))
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("terminal.shortcuts.tmux.collection.\(collection.id)")
                        Spacer(minLength: 0)
                        Button("Duplicate to iPhone") {
                            var result = (added: 0, skipped: 0)
                            store.update { result = $0.duplicate(collection, aliases: aliases, hiddenNames: hidden) }
                            duplicateNote = Self.duplicateNote(title: collection.title, result: result)
                        }
                        .font(VoiceMuxFont.footnote)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("terminal.shortcuts.tmux.duplicate.\(collection.id)")
                    }
                }
                .shortcutSettingsListRowSurface()
            }
        } header: {
            VoiceMuxSectionHeader("From tmux")
        } footer: {
            Text(duplicateNote ?? "Set in this server's tmux config. Duplicate one to edit a copy on this iPhone.")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
    }

    /// A tmux collection row's count: the aliases the palette shows, then how many are hidden, if any.
    static func aliasCount(total: Int, hidden: Int) -> String {
        let visible = total - hidden
        let count = visible == 1 ? "1 alias" : "\(visible) aliases"
        return hidden > 0 ? "\(count), \(hidden) hidden" : count
    }

    static func duplicateNote(title: String, result: (added: Int, skipped: Int)) -> String {
        guard result.added > 0 else {
            return "Nothing in \(title) could be copied: each alias is an insert, or more than one step."
        }
        let copied = result.added == 1 ? "1 alias" : "\(result.added) aliases"
        guard result.skipped > 0 else { return "Copied \(copied) to \(title)." }
        let skipped = result.skipped == 1 ? "1 couldn't be" : "\(result.skipped) couldn't be"
        return "Copied \(copied) to \(title); \(skipped) (an insert, or more than one step)."
    }

    private func favoriteCount(in collection: ShortcutCollectionID) -> Int {
        store.snapshot.shortcuts(in: collection).filter { store.snapshot.isFavorite($0.id) }.count
    }

    private func collectionRow(_ collection: ShortcutCollection) -> some View {
        NavigationLink {
            ShortcutCollectionDetailView(
                store: store,
                collectionID: collection.id,
                addShortcut: {
                    editorRequest = .new(defaultCollection: collection.id, snapshot: store.snapshot)
                },
                editShortcut: { shortcut in
                    editorRequest = .edit(shortcut, snapshot: store.snapshot)
                },
                editCollection: {
                    if let current = store.snapshot.collection(id: collection.id) {
                        collectionEditorRequest = .edit(current)
                    }
                }
            )
        } label: {
            collectionRowLabel(collection)
        }
    }

    private func collectionRowLabel(_ collection: ShortcutCollection) -> some View {
        ShortcutCollectionSettingsRow(
            collection: collection,
            totalCount: store.snapshot.shortcuts(in: collection.id).count,
            visibleCount: store.snapshot.visibleShortcuts(in: collection.id).count,
            favoriteCount: favoriteCount(in: collection.id)
        )
    }
}

/// A server's tmux collection's aliases, hidden ones marked, each hidden from the palette or shown again here.
private struct TmuxCollectionAliasList: View {
    @ObservedObject var store: ShortcutStore
    let tmux: TmuxSessionConfig?
    let collection: TmuxCollection

    var body: some View {
        let source = ShortcutPaletteSource(snapshot: store.snapshot, tmux: tmux)
        TmuxAliasListView(
            title: collection.title,
            aliases: source.allAliases(in: collection),
            hiding: TmuxAliasHiding(hiddenNames: source.hiddenAliasNames) { alias in
                guard let tmux else { return }
                let key = ShortcutPaletteSource.favoriteKey(serverID: tmux.serverID, alias: alias.name)
                store.update { $0.setTmuxHidden(!source.isHidden(alias), key: key) }
            }
        )
    }
}

private struct ShortcutCollectionDetailView: View {
    @ObservedObject var store: ShortcutStore
    let collectionID: ShortcutCollectionID
    let addShortcut: () -> Void
    let editShortcut: (Shortcut) -> Void
    let editCollection: () -> Void
    @State private var editMode: EditMode = .inactive

    private var hasMissingDefaultShortcuts: Bool {
        !store.snapshot.missingStarterShortcuts(
            in: collectionID,
            from: StarterShortcuts.all
        ).isEmpty
    }

    var body: some View {
        List {
            Section {
                ForEach(store.snapshot.shortcuts(in: collectionID)) { shortcut in
                    ShortcutSettingsEditableRow(
                        shortcut: shortcut,
                        isFavorite: store.snapshot.isFavorite(shortcut.id),
                        editShortcut: {
                            editShortcut(shortcut)
                        },
                        toggleFavorite: {
                            store.update {
                                $0.setFavorite(!$0.isFavorite(shortcut.id), shortcutID: shortcut.id)
                            }
                        },
                        deleteShortcut: {
                            store.update { $0.deleteShortcut(id: shortcut.id) }
                        },
                        toggleHidden: {
                            store.update { $0.setHidden(!shortcut.isHidden, shortcutID: shortcut.id) }
                        }
                    )
                    .shortcutSettingsListRowSurface()
                }
                .onDelete { indexSet in
                    let shortcuts = store.snapshot.shortcuts(in: collectionID)
                    store.update { snapshot in
                        for index in indexSet {
                            snapshot.deleteShortcut(id: shortcuts[index].id)
                        }
                    }
                }
                .onMove { source, destination in
                    store.update {
                        $0.moveShortcuts(in: collectionID, from: source, to: destination)
                    }
                }
                if !editMode.isEditing {
                    Button(action: addShortcut) { VoiceMuxAddRowLabel("Add Shortcut") }
                        .accessibilityIdentifier("shortcuts.shortcuts.add").shortcutSettingsListRowSurface()
                }
            } footer: {
                Text("Swipe to favorite, hide, or delete. Use Edit to reorder.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }

            if hasMissingDefaultShortcuts {
                Section {
                    Button {
                        withAnimation {
                            store.update {
                                $0.restoreMissingStarters(in: collectionID, starters: StarterShortcuts.all)
                            }
                        }
                    } label: {
                        ResetToDefaultsLabel(title: "Restore Missing Defaults")
                    }
                    .shortcutSettingsListRowSurface()
                } footer: {
                    Text("Re-adds deleted built-in shortcuts. Existing shortcuts and edits stay unchanged.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
        }
        .navigationTitle(store.snapshot.collectionTitle(collectionID))
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .voicemuxAppGroupedScrollBackground()
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                EditButton()

                Menu {
                    Button("Rename Collection") {
                        editCollection()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Collection Actions")
            }
        }
        .environment(\.editMode, $editMode)
    }
}

private extension View {
    func shortcutSettingsListRowSurface() -> some View {
        homeListRowSurface()
    }
}

private struct ShortcutSettingsEditableRow: View {
    @Environment(\.editMode) private var editMode

    let shortcut: Shortcut
    let isFavorite: Bool
    let editShortcut: () -> Void
    let toggleFavorite: () -> Void
    let deleteShortcut: () -> Void
    let toggleHidden: () -> Void

    var body: some View {
        ShortcutSettingsRow(
            shortcut: shortcut,
            isFavorite: isFavorite
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if !isEditing {
                editShortcut()
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isEditing {
                Button(action: toggleFavorite) {
                    Label(isFavorite ? "Unfavorite" : "Favorite", systemImage: "star")
                }
                .tint(.yellow)
            }
        }
        .swipeActions(edge: .trailing) {
            if !isEditing {
                Button(role: .destructive) {
                    deleteShortcut()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(Color(uiColor: .systemRed))

                Button {
                    toggleHidden()
                } label: {
                    Label(shortcut.isHidden ? "Show" : "Hide", systemImage: shortcut.isHidden ? "eye" : "eye.slash")
                }
                .tint(VoiceMuxAccent.fill)
            }
        }
    }

    private var isEditing: Bool {
        editMode?.wrappedValue.isEditing == true
    }
}

private struct ShortcutSettingsRow: View {
    let shortcut: Shortcut
    let isFavorite: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(shortcut.title)
                .font(GhosttyShortcutTypography.shortcutCommandFull)
                .foregroundStyle(VoiceMuxAppPalette.secondary(when: shortcut.isHidden))
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            if let hint = shortcut.hint, !hint.isEmpty {
                Text(hint)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if isFavorite {
                Image(systemName: "star.fill")
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Favorite")
            }

            if shortcut.isHidden {
                Image(systemName: "eye.slash")
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityLabel("Hidden")
            }

            RowChevron()
        }
    }
}

private struct ShortcutCollectionSettingsRow: View {
    let collection: ShortcutCollection
    let totalCount: Int
    let visibleCount: Int
    let favoriteCount: Int

    var body: some View {
        // As Home's rows: the glyph alone in the theme's accent, the title over one secondary line.
        HStack(spacing: 14) {
            ShortcutCollectionIconView(icon: collection.icon)
                .foregroundStyle(VoiceMuxAccent.fill)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(collection.title)
                    .font(VoiceMuxFont.body)
                    .foregroundStyle(GhosttySheetPalette.primary)
                Text(summary)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }

            Spacer()

            if favoriteCount > 0 {
                VoiceMuxBadge("\(favoriteCount)", systemImage: "star.fill")
            }
        }
        .padding(.vertical, 3)
    }

    private var summary: String {
        if totalCount == visibleCount {
            "\(visibleCount) shortcuts"
        } else {
            "\(visibleCount) visible of \(totalCount)"
        }
    }
}
