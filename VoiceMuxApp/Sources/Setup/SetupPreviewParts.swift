import SwiftUI

/// The toolbar's dropdown, open: what `ToolbarMenuKey` (Ghostty/ToolbarMenuHost.swift) shows under a menu key.
enum SetupPreviewMenu: Equatable {
    /// A tmux alias menu (`@voicemux-menu-<name>`), as `InputSurfaceMenuButton` opens it.
    case tmux(TmuxMenu)
    /// The `hist` key's shell history, as `ShellHistoryMenuButton` opens it, with these sample commands, newest
    /// first as a pane's history is.
    case history([String])

    static let sample = SetupPreviewMenu.history(["git status", "npm test", "make build"])
}

/// The shortcuts the previews label a shortcut item with: a step sets its `ShortcutStore`'s.
private struct SetupPreviewShortcutsKey: EnvironmentKey {
    static let defaultValue: [Shortcut] = []
}

extension EnvironmentValues {
    var setupPreviewShortcuts: [Shortcut] {
        get { self[SetupPreviewShortcutsKey.self] }
        set { self[SetupPreviewShortcutsKey.self] = newValue }
    }
}

/// What the setup previews draw, from the same resolver the terminal's toolbar and composer row use: this iPhone's
/// own lists, with no server's tmux config, so the wizard shows the user's choices.
enum SetupPreviewRows {
    static func toolbarItems(settings: TerminalSettings, shortcuts: [Shortcut]) -> [InputSurfaceItem] {
        InputSurfaceResolver.items(kind: .toolbar, profile: nil, config: nil, settings: settings, shortcuts: shortcuts)
    }

    /// Shell history when the user set nothing, as the composer row has.
    static func composerItems(settings: TerminalSettings, shortcuts: [Shortcut]) -> [InputSurfaceItem] {
        InputSurfaceResolver.items(kind: .composer, profile: nil, config: nil, settings: settings, shortcuts: shortcuts)
    }

    enum MenuRow: Equatable {
        case header(String)
        case entry(title: String, symbol: String?)
        case divider
    }

    /// The open menu's rows. History is drawn as `ShellHistoryPanel` draws it: the header, then the commands
    /// reversed, oldest at the top and the newest nearest the key, at most the history depth. A tmux menu lists its
    /// aliases in order with its dividers, each with its symbol only when every alias has one.
    static func menuRows(_ menu: SetupPreviewMenu, settings: TerminalSettings) -> [MenuRow] {
        switch menu {
        case .history(let commands):
            let limit = settings.shellHistoryLimit
            let header = ShellHistory.header(shell: .zsh, serverName: sampleServerName, limit: limit)
            return [.header(header)] + commands.prefix(limit).reversed().map {
                .entry(title: ShellHistoryMenuButton.menuTitle($0), symbol: nil)
            }
        case .tmux(let menu):
            return menu.entries.map { entry in
                switch entry {
                case .alias(let alias): .entry(title: alias.label, symbol: menu.showsIcons ? alias.symbol : nil)
                case .divider: .divider
                }
            }
        }
    }

    /// The toolbar item the menu opens from: the `hist` key for history, the item that is this menu for a tmux
    /// menu; nil when the toolbar has no such item.
    static func menuAnchorIndex(_ menu: SetupPreviewMenu, in items: [InputSurfaceItem]) -> Int? {
        items.firstIndex { item in
            switch (menu, item.action) {
            case (.history, .key(.history)): true
            case (.tmux(let menu), .menu(let other)): menu.name == other.name
            default: false
            }
        }
    }

    /// The toolbar a menu opens from, and the item it stands on. A server whose tmux sets a menu puts it on its
    /// toolbar, and this iPhone's own toolbar can't hold one, so a tmux menu that isn't there gets its key at the
    /// end. History opens from the `hist` key when there is one, and from the leading edge when not.
    static func menuToolbar(
        _ menu: SetupPreviewMenu, items: [InputSurfaceItem]
    ) -> (items: [InputSurfaceItem], anchor: Int?) {
        if let anchor = menuAnchorIndex(menu, in: items) { return (items, anchor) }
        guard case .tmux(let tmuxMenu) = menu else { return (items, nil) }
        let item = InputSurfaceItem(
            id: "menu.\(tmuxMenu.name).\(items.count)", label: tmuxMenu.label, symbol: tmuxMenu.symbol,
            origin: .tmux, action: .menu(tmuxMenu)
        )
        return (items + [item], items.count)
    }

    /// Which items fit in `room`, each `widths[i]` wide and `spacing` apart: as many leading ones as fit, and the
    /// open item `keeping` always, in place of the last that fit when it isn't among them.
    static func visibleIndices(widths: [CGFloat], room: CGFloat, spacing: CGFloat = 0, keeping: Int?) -> [Int] {
        func prefix(_ indices: Range<Int>, in room: CGFloat) -> [Int] {
            var used: CGFloat = 0
            var shown: [Int] = []
            for index in indices {
                let next = used + widths[index] + (shown.isEmpty ? 0 : spacing)
                guard next <= room else { break }
                used = next
                shown.append(index)
            }
            return shown
        }
        let leading = prefix(widths.indices, in: room)
        guard let keeping, widths.indices.contains(keeping), !leading.contains(keeping) else { return leading }
        let before = prefix(0..<keeping, in: room - widths[keeping] - spacing)
        return before + [keeping]
    }

    /// The server the history header names.
    static let sampleServerName = "devbox"
}

/// The colours a preview takes from its theme, without `voicemuxAppTheme`, which sets the app's accent for every
/// screen: the terminal's background behind the chrome, light or dark chrome as the theme is, and its accent.
private struct SetupPreviewTheme {
    let theme: TerminalTheme

    var backdrop: Color { Color(uiColor: theme.terminalBackgroundUIColor) }
    var accent: Color { VoiceMuxAccent.color(for: theme) }
    var onAccent: Color { Color(uiColor: theme.accentInkUIColor) }
    var colorScheme: ColorScheme { theme.isLight ? .light : .dark }
}

/// The compact toolbar's measures, as the terminal's toolbar draws them on a phone.
private enum SetupPreviewSizing {
    static let keyWidth = GhosttyKeyboardChromeSizing.compactToolbarKeyWidth
    static let buttonWidth = GhosttyKeyboardChromeSizing.compactDockButtonWidth
    static let height = GhosttyKeyboardChromeSizing.dockButtonHeight
    /// The compact key group's gap and padding (`GhosttyKeyboardChrome.keySpacing` and `groupPadding`).
    static let spacing: CGFloat = 1
    static let padding: CGFloat = 3
    /// Between the screen's edge and the chrome.
    static let inset: CGFloat = 8
    static let cornerRadius: CGFloat = 16
    /// The width the phone's own chrome spans, which the previews are laid out at.
    @MainActor static var phoneWidth: CGFloat { UIScreen.main.bounds.width }
    static let labelFont = VoiceMuxFont.fixed(GhosttyKeyboardChromeSizing.keyLabelFontSize, weight: .semibold)

    static func width(of item: InputSurfaceItem) -> CGFloat {
        let font = VoiceMuxFont.uiFixed(GhosttyKeyboardChromeSizing.keyLabelFontSize, weight: .semibold)
        return GhosttyKeyboardChromeSizing.toolbarItemWidth(item, keyWidth: keyWidth) {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }
    }

    /// The items the row shows (`SetupPreviewRows.visibleIndices`) when it is `width` wide, with the composer and
    /// keyboard group at its end.
    static func visibleIndices(_ items: [InputSurfaceItem], rowWidth: CGFloat, keeping anchor: Int?) -> [Int] {
        let room = rowWidth - buttonGroupWidth - gap - padding * 2
        return SetupPreviewRows.visibleIndices(widths: items.map(width(of:)), room: room, spacing: spacing, keeping: anchor)
    }

    /// Where item `anchor` starts in the row, from the row's leading edge, when `visible` are shown.
    static func leadingEdge(of anchor: Int, visible: [Int], in items: [InputSurfaceItem]) -> CGFloat {
        padding + visible.prefix { $0 != anchor }.reduce(0) { $0 + width(of: items[$1]) + spacing }
    }

    /// The composer and keyboard group's width, and the least gap to the keys.
    static let buttonGroupWidth = buttonWidth * 2 + spacing + padding * 2
    static let gap: CGFloat = 8
}

/// An item's label as the toolbar and composer row show it: its title in the keys' face, and a chevron for a menu
/// and the history key, turned up while its menu is open.
private struct SetupPreviewItemLabel: View {
    let item: InputSurfaceItem
    var isOpen = false

    private var opensMenu: Bool {
        switch item.action {
        case .key(.history), .menu: true
        default: false
        }
    }

    var body: some View {
        HStack(spacing: GhosttyKeyboardChromeSizing.toolbarMenuChevronSpacing) {
            Text(item.label)
                .font(SetupPreviewSizing.labelFont)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if opensMenu {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
        }
        .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
    }
}

/// The bottom of a terminal: its background, rounded as the mini terminal is.
/// The chrome is laid out at the phone's own width and drawn scaled down to the card, so a row shows the keys the
/// phone's toolbar would, not fewer for the page's margins.
private struct SetupPreviewBackdrop<Content: View>: View {
    let theme: TerminalTheme
    @ViewBuilder let content: Content
    @State private var width: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let colors = SetupPreviewTheme(theme: theme)
        let inset = SetupPreviewSizing.inset
        let phone = SetupPreviewSizing.phoneWidth - inset * 2
        let available = max(width - inset * 2, 0)
        let scale = available > 0 ? min(1, available / phone) : 1
        content
            .frame(width: available > 0 && scale == 1 ? available : phone, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: available, height: contentHeight * scale, alignment: .topLeading)
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .background(colors.backdrop)
            .clipShape(RoundedRectangle(cornerRadius: SetupPreviewSizing.cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: SetupPreviewSizing.cornerRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
            }
            .environment(\.colorScheme, colors.colorScheme)
    }
}

/// The terminal's toolbar row as it will look with `settings`: the key group at the leading edge, hugging its keys,
/// and the composer and keyboard buttons at the trailing edge. One page: keys past it aren't shown.
struct SetupToolbarPreview: View {
    let settings: TerminalSettings
    /// The item whose menu is open, its chevron turned up.
    var openItemIndex: Int?
    @Environment(\.setupPreviewShortcuts) private var shortcuts

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    init(settings: TerminalSettings, openItemIndex: Int?) {
        self.settings = settings
        self.openItemIndex = openItemIndex
    }

    var body: some View {
        SetupPreviewBackdrop(theme: settings.theme) {
            SetupToolbarPreviewRow(
                items: SetupPreviewRows.toolbarItems(settings: settings, shortcuts: shortcuts),
                openItemIndex: openItemIndex
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Toolbar preview")
        .accessibilityIdentifier("setup.preview.toolbar")
    }
}

private struct SetupToolbarPreviewRow: View {
    let items: [InputSurfaceItem]
    let openItemIndex: Int?

    var body: some View {
        GeometryReader { proxy in
            let visible = SetupPreviewSizing.visibleIndices(items, rowWidth: proxy.size.width, keeping: openItemIndex)
            HStack(spacing: 0) {
                HStack(spacing: SetupPreviewSizing.spacing) {
                    ForEach(visible, id: \.self) { index in
                        let item = items[index]
                        SetupPreviewItemLabel(item: item, isOpen: index == openItemIndex)
                            .frame(width: SetupPreviewSizing.width(of: item), height: SetupPreviewSizing.height)
                            .accessibilityIdentifier("setup.preview.toolbar.item.\(index)")
                    }
                }
                .padding(.horizontal, SetupPreviewSizing.padding)
                .ghosttyToolbarGroupSurface()
                Spacer(minLength: SetupPreviewSizing.gap)
                HStack(spacing: SetupPreviewSizing.spacing) {
                    ForEach(["square.and.pencil", "keyboard"], id: \.self) { symbol in
                        Image(systemName: symbol)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
                            .frame(width: SetupPreviewSizing.buttonWidth, height: SetupPreviewSizing.height)
                    }
                }
                .padding(.horizontal, SetupPreviewSizing.padding)
                .ghosttyToolbarGroupSurface()
                .accessibilityHidden(true)
            }
        }
        .frame(height: SetupPreviewSizing.height)
    }
}

/// The composer as it will look with `settings`: its placeholder over its button row, which holds `+`, the
/// composer row's items, the microphone and the send button.
struct SetupComposerPreview: View {
    let settings: TerminalSettings
    @Environment(\.setupPreviewShortcuts) private var shortcuts

    init(settings: TerminalSettings) {
        self.settings = settings
    }

    var body: some View {
        let colors = SetupPreviewTheme(theme: settings.theme)
        let items = SetupPreviewRows.composerItems(settings: settings, shortcuts: shortcuts)
        SetupPreviewBackdrop(theme: settings.theme) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Compose…")
                    .font(VoiceMuxFont.body)
                    .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
                    .accessibilityHidden(true)
                HStack(spacing: 14) {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .regular))
                        .accessibilityHidden(true)
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        SetupPreviewItemLabel(item: item)
                            .accessibilityIdentifier("setup.preview.composer.item.\(index)")
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "mic")
                        .font(.system(size: 18, weight: .regular))
                        .accessibilityHidden(true)
                    // The compact accent circle, as the preview's toolbar uses the compact keys.
                    Image(systemName: "arrow.up")
                        .font(.system(size: AccentCircleMetrics.glyphSize(isCompact: true), weight: .bold))
                        .foregroundStyle(colors.onAccent)
                        .frame(
                            width: AccentCircleMetrics.diameter(isCompact: true),
                            height: AccentCircleMetrics.diameter(isCompact: true)
                        )
                        .background { Circle().fill(colors.accent) }
                        .accessibilityHidden(true)
                }
                .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .ghosttyChromeGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), isInteractive: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Composer preview")
        .accessibilityIdentifier("setup.preview.composer")
    }
}

/// A toolbar menu, open over the toolbar: the history panel or a tmux menu's dropdown, standing on its key with
/// the key's chevron turned up (`SetupPreviewRows.menuToolbar`).
struct SetupMenuPreview: View {
    let settings: TerminalSettings
    let menu: SetupPreviewMenu
    @Environment(\.setupPreviewShortcuts) private var shortcuts

    init(settings: TerminalSettings, menu: SetupPreviewMenu) {
        self.settings = settings
        self.menu = menu
    }

    private static let maxHistoryWidth: CGFloat = 360
    private static let maxDropdownWidth: CGFloat = 250

    var body: some View {
        let (items, anchor) = SetupPreviewRows.menuToolbar(
            menu, items: SetupPreviewRows.toolbarItems(settings: settings, shortcuts: shortcuts)
        )
        SetupPreviewBackdrop(theme: settings.theme) {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { proxy in
                    // The history list is most of the screen wide, as its panel is; a tmux dropdown is UIKit's.
                    let width = switch menu {
                    case .history: min(proxy.size.width * 0.85, Self.maxHistoryWidth)
                    case .tmux: min(Self.maxDropdownWidth, proxy.size.width)
                    }
                    let visible = SetupPreviewSizing.visibleIndices(items, rowWidth: proxy.size.width, keeping: anchor)
                    let keyEdge = anchor.map { SetupPreviewSizing.leadingEdge(of: $0, visible: visible, in: items) }
                    // The history list stands at the leading edge; a tmux dropdown on its key, kept on screen.
                    let x: CGFloat = switch menu {
                    case .history: 0
                    case .tmux: min(max(keyEdge ?? 0, 0), max(proxy.size.width - width, 0))
                    }
                    SetupMenuPreviewPanel(rows: SetupPreviewRows.menuRows(menu, settings: settings))
                        .frame(width: width, alignment: .leading)
                        .offset(x: x)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .frame(height: panelHeight)
                SetupToolbarPreviewRow(items: items, openItemIndex: anchor)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu preview")
        .accessibilityIdentifier("setup.preview.menu")
    }

    /// Room for the rows: a header and entry about 34 points each, a divider 8.
    private var panelHeight: CGFloat {
        let rows = SetupPreviewRows.menuRows(menu, settings: settings)
        let height = rows.reduce(CGFloat(6)) { total, row in
            switch row {
            case .header: total + 34
            case .entry: total + 38
            case .divider: total + 9
            }
        }
        return min(height, 240)
    }
}

private struct SetupMenuPreviewPanel: View {
    let rows: [SetupPreviewRows.MenuRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                switch row {
                case .header(let title):
                    Text(title)
                        .font(VoiceMuxFont.caption)
                        .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("setup.preview.menu.header")
                case .entry(let title, let symbol):
                    HStack(spacing: 10) {
                        Text(title)
                            .font(VoiceMuxFont.footnote)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let symbol {
                            Image(systemName: symbol)
                                .font(.system(size: 15))
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
                    .frame(minHeight: 24)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("setup.preview.menu.row.\(index)")
                case .divider:
                    // UIKit's gap between a menu's sections.
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(height: 8)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.bottom, 6)
        .toolbarPanelSurface()
    }
}
