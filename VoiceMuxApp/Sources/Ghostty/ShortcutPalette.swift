import SwiftUI

struct ShortcutPalette: View {
    @ObservedObject var store: ShortcutStore

    let executeShortcut: (Shortcut) -> Void
    let onAddShortcut: () -> Void
    let onEditShortcut: (Shortcut) -> Void
    let onOpenSettings: () -> Void
    /// The session's server's tmux config, whose collections are tabs here.
    var tmux: TmuxSessionConfig? = nil
    /// Runs one of the server's aliases; false when it didn't run.
    var runAlias: (TmuxAlias) -> Bool = { _ in false }
    /// Shows what one of the server's aliases sends.
    var showAliasDetail: (TmuxAlias) -> Void = { _ in }
    /// The focused pane's shell history, a tab after the others, and where a picked command goes. Nil without a
    /// tmux session.
    var shellHistory: (source: ShellHistorySource, onPick: (String) -> Void)? = nil

    @State private var pendingDelete: Shortcut?
    /// Whether the shell history tab is shown, in place of the selected one.
    @State private var showsShellHistory = false
    /// The tmux collection shown, when one is: kept here rather than in the store, as it belongs to a server.
    @State private var tmuxSelection: String?

    private var source: ShortcutPaletteSource {
        ShortcutPaletteSource(snapshot: store.snapshot, tmux: tmux)
    }

    var body: some View {
        VStack(spacing: 10) {
            tabRail
            paletteContent
                .frame(height: currentContentHeight, alignment: .center)
        }
        .padding(.top, 10)
        .padding(.horizontal, 10)
        .padding(.bottom, 11)
        .frame(maxWidth: ShortcutPaletteLayout.paletteWidth)
        .shortcutPalettePanelSurface()
        .confirmationDialog(
            "Delete Shortcut",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingDelete = nil
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            if let shortcut = pendingDelete {
                Button("Delete \(shortcut.title)", role: .destructive) {
                    store.update { $0.deleteShortcut(id: shortcut.id) }
                    pendingDelete = nil
                }
            }
        } message: {
            if let shortcut = pendingDelete {
                Text("This removes \(shortcut.title) from the palette and Favorites.")
            }
        }
    }

    private var currentContentHeight: CGFloat {
        isFavoritesEmpty ? ShortcutPaletteLayout.emptyContentHeight : ShortcutPaletteLayout.populatedContentHeight
    }

    private var isFavoritesEmpty: Bool {
        !isShowingShellHistory && selectedTab == .store(.favorites) && selectedShortcuts.isEmpty
            && selectedAliases.isEmpty
    }

    private var isShowingShellHistory: Bool { showsShellHistory && shellHistory != nil }

    private var selectedTab: ShortcutPaletteTab {
        let tabs = source.tabs
        if let tmuxSelection, tabs.contains(.tmux(tmuxSelection)) { return .tmux(tmuxSelection) }
        if tabs.contains(.store(store.snapshot.lastSelectedTab)) { return .store(store.snapshot.lastSelectedTab) }
        return tabs.first ?? .store(.favorites)
    }

    private var tabRail: some View {
        HStack(spacing: 9) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(source.tabs) { tab in
                        switch tab {
                        case .store(let storeTab):
                            ShortcutPaletteTabButton(
                                tab: storeTab,
                                snapshot: store.snapshot,
                                isSelected: !isShowingShellHistory && selectedTab == tab
                            ) {
                                tmuxSelection = nil
                                showsShellHistory = false
                                store.update { $0.setLastSelectedTab(storeTab) }
                            }
                        case .tmux(let id):
                            if let collection = source.collection(id) {
                                TmuxCollectionTabButton(
                                    collection: collection, isSelected: !isShowingShellHistory && selectedTab == tab
                                ) {
                                    tmuxSelection = id
                                    showsShellHistory = false
                                }
                            }
                        }
                    }
                    if shellHistory != nil {
                        ShellHistoryTabButton(isSelected: isShowingShellHistory) { showsShellHistory = true }
                    }
                }
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42, alignment: .leading)
            .shortcutPaletteCapsuleSurface(isPressed: false)

            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(GhosttyShortcutTypography.chromeIcon)
                    .frame(width: 42, height: 42)
                    .shortcutPaletteCircleSurface(isPressed: false)
            }
            .buttonStyle(.plain)
            .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
            .accessibilityLabel("Shortcut Settings")
            .accessibilityIdentifier("terminal.shortcuts.settings")
        }
    }

    @ViewBuilder
    private var paletteContent: some View {
        if isShowingShellHistory, let shellHistory {
            ShellHistoryPaletteList(
                cache: shellHistory.source.cache,
                pane: shellHistory.source.focusedPane(),
                serverName: shellHistory.source.serverName,
                pick: shellHistory.onPick
            )
        } else if isFavoritesEmpty {
            EmptyFavoritesView(addShortcut: onAddShortcut)
        } else {
            ShortcutGridView(
                shortcuts: selectedShortcuts,
                aliases: selectedAliases,
                isFavoriteAlias: { source.isFavorite($0) },
                runAlias: run,
                toggleFavoriteAlias: toggleFavorite,
                showAliasDetail: showAliasDetail,
                allowsAdd: selectedTab == .store(.favorites),
                isFavorite: { store.snapshot.isFavorite($0) },
                executeShortcut: executeShortcut,
                toggleFavorite: toggleFavorite,
                editShortcut: onEditShortcut,
                deleteShortcut: { pendingDelete = $0 },
                addShortcut: onAddShortcut
            )
        }
    }

    private var selectedShortcuts: [Shortcut] {
        switch selectedTab {
        case .store(.favorites):
            return store.snapshot.favoriteShortcuts
        case .store(.collection(let collection)):
            return source.shortcuts(in: collection)
        case .store(.appAction), .tmux:
            return []
        }
    }

    /// The server's aliases the selected tab shows: a tmux collection's, or the favourite ones under Favorites.
    private var selectedAliases: [TmuxAlias] {
        switch selectedTab {
        case .store(.favorites): source.favoriteAliases
        case .tmux(let id): source.collection(id).map { source.aliases(in: $0) } ?? []
        case .store: []
        }
    }

    /// A failure is logged where aliases run (`InputSurfaceItemRunner`).
    private func run(_ alias: TmuxAlias) {
        _ = runAlias(alias)
    }

    private func toggleFavorite(_ alias: TmuxAlias) {
        guard let tmux else { return }
        let key = ShortcutPaletteSource.favoriteKey(serverID: tmux.serverID, alias: alias.name)
        let favorite = !source.isFavorite(alias)
        store.update { $0.setTmuxFavorite(favorite, key: key) }
    }

    private func toggleFavorite(_ shortcut: Shortcut) {
        store.update {
            $0.setFavorite(!$0.isFavorite(shortcut.id), shortcutID: shortcut.id)
        }
    }
}

private enum ShortcutPaletteLayout {
    static let paletteWidth: CGFloat = 420
    static let shortcutTileHeight: CGFloat = 52
    static let shortcutTileCornerRadius: CGFloat = 14
    static let shortcutGridSpacing: CGFloat = 10
    static let shortcutGridVerticalBreathingRoom: CGFloat = 10
    static let populatedContentHeight: CGFloat =
        shortcutTileHeight * 2 + shortcutGridSpacing + shortcutGridVerticalBreathingRoom
    static let emptyContentHeight: CGFloat = 74
}

private struct ShortcutGridView: View {
    let shortcuts: [Shortcut]
    var aliases: [TmuxAlias] = []
    var isFavoriteAlias: (TmuxAlias) -> Bool = { _ in false }
    var runAlias: (TmuxAlias) -> Void = { _ in }
    var toggleFavoriteAlias: (TmuxAlias) -> Void = { _ in }
    var showAliasDetail: (TmuxAlias) -> Void = { _ in }
    let allowsAdd: Bool
    let isFavorite: (UUID) -> Bool
    let executeShortcut: (Shortcut) -> Void
    let toggleFavorite: (Shortcut) -> Void
    let editShortcut: (Shortcut) -> Void
    let deleteShortcut: (Shortcut) -> Void
    let addShortcut: () -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 94, maximum: 122), spacing: ShortcutPaletteLayout.shortcutGridSpacing),
    ]

    var body: some View {
        if tileCount > 6 {
            ScrollView(.vertical, showsIndicators: false) {
                shortcutGrid
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: .infinity)
        } else {
            shortcutGrid
                .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    private var tileCount: Int {
        shortcuts.count + aliases.count + (allowsAdd ? 1 : 0)
    }

    private var shortcutGrid: some View {
        LazyVGrid(columns: columns, spacing: ShortcutPaletteLayout.shortcutGridSpacing) {
            ForEach(shortcuts) { shortcut in
                ShortcutTile(
                    shortcut: shortcut,
                    isFavorite: isFavorite(shortcut.id),
                    execute: { executeShortcut(shortcut) },
                    toggleFavorite: { toggleFavorite(shortcut) },
                    edit: { editShortcut(shortcut) },
                    delete: { deleteShortcut(shortcut) }
                )
            }

            ForEach(aliases, id: \.name) { alias in
                TmuxAliasTile(
                    alias: alias,
                    isFavorite: isFavoriteAlias(alias),
                    run: { runAlias(alias) },
                    toggleFavorite: { toggleFavoriteAlias(alias) },
                    showDetail: { showAliasDetail(alias) }
                )
            }

            if allowsAdd {
                AddShortcutTile(isEmpty: shortcuts.isEmpty && aliases.isEmpty, action: addShortcut)
            }
        }
    }
}

private struct AddShortcutTile: View {
    let isEmpty: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                Text(isEmpty ? "Add Shortcut" : "Add")
                    .font(GhosttyShortcutTypography.addShortcutTileTitle(isEmpty: isEmpty))
            }
            .frame(height: ShortcutPaletteLayout.shortcutTileHeight)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ShortcutTileButtonStyle())
        .accessibilityIdentifier("terminal.shortcuts.add")
    }
}

private struct ShortcutPaletteTabButton: View {
    let tab: ShortcutPaletteTabID
    let snapshot: ShortcutStoreSnapshot
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ShortcutPaletteTabIcon(tab: tab, snapshot: snapshot)
        }
        .buttonStyle(.plain)
        .frame(width: 38, height: 34)
        .contentShape(Capsule())
        .foregroundStyle(isSelected ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.78))
        .background(isSelected ? ShortcutPaletteStyle.embeddedFill : Color.clear, in: Capsule())
        .overlay {
            if isSelected {
                Capsule()
                    .stroke(ShortcutPaletteStyle.embeddedStroke, lineWidth: 1)
            }
        }
        .accessibilityLabel(snapshot.displayTitle(for: tab))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("terminal.shortcuts.tab.\(tab.id)")
    }
}

/// A tab for one of the server's tmux collections: its label, or a terminal symbol, marked "tmux".
private struct TmuxCollectionTabButton: View {
    let collection: TmuxCollection
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                if let label = collection.label {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "terminal")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text("tmux")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color.secondary.opacity(0.8))
            }
        }
        .buttonStyle(.plain)
        .frame(width: 38, height: 34)
        .contentShape(Capsule())
        .foregroundStyle(isSelected ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.78))
        .background(isSelected ? ShortcutPaletteStyle.embeddedFill : Color.clear, in: Capsule())
        .overlay {
            if isSelected {
                Capsule()
                    .stroke(ShortcutPaletteStyle.embeddedStroke, lineWidth: 1)
            }
        }
        .accessibilityLabel("\(collection.title), tmux")
        .accessibilityIdentifier("terminal.shortcuts.tab.tmux.\(collection.id)")
    }
}

/// The shell history tab: a clock, as the toolbar's history key has.
private struct ShellHistoryTabButton: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "clock")
                .font(.system(size: 14, weight: .semibold))
        }
        .buttonStyle(.plain)
        .frame(width: 38, height: 34)
        .contentShape(Capsule())
        .foregroundStyle(isSelected ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.78))
        .background(isSelected ? ShortcutPaletteStyle.embeddedFill : Color.clear, in: Capsule())
        .overlay {
            if isSelected {
                Capsule()
                    .stroke(ShortcutPaletteStyle.embeddedStroke, lineWidth: 1)
            }
        }
        .accessibilityLabel(TerminalToolbarKey.history.settingsTitle)
        .accessibilityIdentifier("terminal.shortcuts.tab.history")
    }
}

/// The focused pane's recent commands, newest first under the shell and server: a tap puts one at the prompt, or
/// in the composer when it's open, without Enter. It shows what `ShellHistoryCache` holds, as the history key's
/// menu does.
private struct ShellHistoryPaletteList: View {
    @ObservedObject var cache: ShellHistoryCache
    let pane: TmuxPaneID?
    let serverName: String
    let pick: (String) -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .task(id: pane) {
                if let pane { cache.prefetch(pane, caller: .palette) }
            }
    }

    @ViewBuilder private var content: some View {
        switch pane.map(cache.state(for:)) ?? .unavailable(.notAShell) {
        case .loaded(let history) where !history.entries.isEmpty:
            VStack(alignment: .leading, spacing: 6) {
                Text(ShellHistory.header(shell: history.shell, serverName: serverName, limit: cache.historyLimit))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.secondary.opacity(0.78))
                    .padding(.horizontal, 4)
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(history.entries.enumerated()), id: \.offset) { index, command in
                            Button {
                                pick(command)
                            } label: {
                                Text(ShellHistoryMenuButton.menuTitle(command))
                                    .font(GhosttyShortcutTypography.shortcutCommandCompact)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                            }
                            .buttonStyle(ShortcutTileButtonStyle())
                            .accessibilityIdentifier("terminal.shortcuts.history.entry.\(index)")
                        }
                    }
                }
            }
        case .loaded:
            note(ShellHistoryMenuButton.emptyTitle)
        case .loading:
            note(ShellHistoryMenuButton.loadingTitle)
        case .unavailable(.notAShell):
            note(ShellHistoryMenuButton.notAShellTitle)
        case .unavailable(.failed):
            note(ShellHistoryMenuButton.failedTitle)
        }
    }

    private func note(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13))
            .foregroundStyle(Color.secondary.opacity(0.78))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("terminal.shortcuts.history.note")
    }
}

/// One of the server's aliases: its label and hint. It is the server's, so it can be favourited here but not edited.
private struct TmuxAliasTile: View {
    let alias: TmuxAlias
    let isFavorite: Bool
    let run: () -> Void
    let toggleFavorite: () -> Void
    let showDetail: () -> Void

    var body: some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Text(alias.label)
                    .font(GhosttyShortcutTypography.shortcutCommandCompact)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                if let hint = alias.hint, !hint.isEmpty {
                    Text(hint)
                        .font(GhosttyShortcutTypography.shortcutHintCompact)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Color.secondary.opacity(0.78))
                }
            }
            .frame(height: ShortcutPaletteLayout.shortcutTileHeight)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ShortcutTileButtonStyle())
        .contextMenu {
            Button {
                toggleFavorite()
            } label: {
                Label(
                    isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "star.slash" : "star"
                )
            }
            Button {
                showDetail()
            } label: {
                Label("Show What It Sends", systemImage: "info.circle")
            }
        }
        .accessibilityLabel(alias.label)
        .accessibilityHint(alias.hint ?? "")
        .accessibilityIdentifier("terminal.shortcuts.alias.\(alias.name)")
    }
}

private struct EmptyFavoritesView: View {
    let addShortcut: () -> Void

    var body: some View {
        HStack {
            Spacer(minLength: 0)

            Button(action: addShortcut) {
                Label("Add Shortcut", systemImage: "plus")
                    .font(GhosttyShortcutTypography.compactControl)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1).padding(.horizontal, 10).frame(minWidth: 176, minHeight: 46).fixedSize()
            }
            .buttonStyle(ShortcutEmptyActionButtonStyle())
            .accessibilityLabel("Add Shortcut")
            .accessibilityIdentifier("terminal.shortcuts.add")

            Spacer(minLength: 0)
        }
        .frame(minHeight: 58)
    }
}

private struct ShortcutTile: View {
    let shortcut: Shortcut
    let isFavorite: Bool
    let execute: () -> Void
    let toggleFavorite: () -> Void
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        Button(action: execute) {
            VStack(spacing: 5) {
                Text(shortcut.title)
                    .font(GhosttyShortcutTypography.shortcutCommandCompact)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                if let hint = shortcut.hint, !hint.isEmpty {
                    Text(hint)
                        .font(GhosttyShortcutTypography.shortcutHintCompact)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(Color.secondary.opacity(0.78))
                }
            }
            .frame(height: ShortcutPaletteLayout.shortcutTileHeight)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ShortcutTileButtonStyle())
        .contextMenu {
            Button {
                toggleFavorite()
            } label: {
                Label(
                    isFavorite ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: isFavorite ? "star.slash" : "star"
                )
            }

            Button {
                edit()
            } label: {
                Label("Edit", systemImage: "pencil")
            }

            Button(role: .destructive) {
                delete()
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityLabel(shortcut.title)
    }
}

private struct ShortcutTileButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = ShortcutPaletteLayout.shortcutTileCornerRadius

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(0.90))
            .padding(.horizontal, 12)
            .shortcutPaletteTileSurface(cornerRadius: cornerRadius, isPressed: configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ShortcutCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(0.90))
            .shortcutPaletteCapsuleSurface(isPressed: configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ShortcutEmptyActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.primary.opacity(0.88))
            .shortcutPaletteEmptyActionSurface(isPressed: configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private enum ShortcutPaletteStyle {
    static let fallbackPanelFill = Color(uiColor: .secondarySystemBackground).opacity(0.72)
    static let fallbackPanelStroke = Color.primary.opacity(0.08)
    static let fallbackControlFill = Color(uiColor: .tertiarySystemFill).opacity(0.70)
    static let fallbackControlPressedFill = Color(uiColor: .quaternarySystemFill).opacity(0.90)
    static let fallbackControlStroke = Color.primary.opacity(0.10)
    static let fallbackShadow = Color.black.opacity(0.20)
    static let panelGlassTint = Color.primary.opacity(0.055)
    static let panelGlassStroke = Color.primary.opacity(0.14)
    static let panelGlassShadow = Color.black.opacity(0.16)
    static let embeddedFill = GhosttyShortcutSurfacePalette.embeddedFill
    static let embeddedPressedFill = GhosttyShortcutSurfacePalette.embeddedPressedFill
    static let embeddedStroke = GhosttyShortcutSurfacePalette.contentStroke
}

private extension View {
    @ViewBuilder
    func shortcutPalettePanelSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)

        if #available(iOS 26.0, *) {
            self
                .glassEffect(.regular.tint(ShortcutPaletteStyle.panelGlassTint), in: shape)
                .overlay {
                    shape.strokeBorder(ShortcutPaletteStyle.panelGlassStroke, lineWidth: 0.75)
                }
                .shadow(color: ShortcutPaletteStyle.panelGlassShadow, radius: 18, y: 10)
                .contentShape(shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .background {
                    shape.fill(ShortcutPaletteStyle.fallbackPanelFill)
                }
                .overlay {
                    shape.strokeBorder(ShortcutPaletteStyle.fallbackPanelStroke, lineWidth: 1)
                }
                .shadow(color: ShortcutPaletteStyle.fallbackShadow, radius: 18, y: 10)
        }
    }

    @ViewBuilder
    func shortcutPaletteTileSurface(cornerRadius: CGFloat, isPressed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        shortcutPaletteEmbeddedSurface(isPressed: isPressed, in: shape)
    }

    @ViewBuilder
    func shortcutPaletteCapsuleSurface(isPressed: Bool) -> some View {
        shortcutPaletteEmbeddedSurface(isPressed: isPressed, in: Capsule())
    }

    @ViewBuilder
    func shortcutPaletteCircleSurface(isPressed: Bool) -> some View {
        shortcutPaletteEmbeddedSurface(isPressed: isPressed, in: Circle())
    }

    func shortcutPaletteEmptyActionSurface(isPressed: Bool) -> some View {
        shortcutPaletteEmbeddedSurface(isPressed: isPressed, in: Capsule())
    }

    func shortcutPaletteEmbeddedSurface<S: InsettableShape>(
        isPressed: Bool,
        in shape: S
    ) -> some View {
        self
            .background(
                isPressed ? ShortcutPaletteStyle.embeddedPressedFill : ShortcutPaletteStyle.embeddedFill,
                in: shape
            )
            .overlay {
                shape
                    .strokeBorder(ShortcutPaletteStyle.embeddedStroke, lineWidth: 1)
            }
            .contentShape(shape)
    }
}
