import SwiftUI
import UIKit

/// A toolbar item that opens a tmux menu (`@voicemux-menu-<name>`): a `ToolbarMenuKey`, its label in the toolbar
/// keys' font with a small chevron that turns up while the menu is open, and a dropdown of the menu's aliases in the
/// order the menu lists them. An entry shows its symbol only when every entry has one. Tapping an entry runs that
/// alias through `onRunItem`, the toolbar's own path.
struct InputSurfaceMenuButton: View {
    let item: InputSurfaceItem
    let menu: TmuxMenu
    let accessibilityIdentifier: String
    let accessibilityHint: String
    var fontSize: CGFloat = GhosttyKeyboardChromeSizing.keyLabelFontSize
    let width: CGFloat
    var height: CGFloat = GhosttyKeyboardChromeSizing.dockButtonHeight
    /// Room either side that takes its touches: the gaps to its neighbours and the group's padding. Above and
    /// below, the group's padding takes them, as the keys' does.
    var touchInsets: GhosttyTouchInsets = .zero
    var verticalTouchPadding: CGFloat = GhosttyKeyboardChromeSizing.controlGroupVerticalPadding
    let isEnabled: Bool
    /// Offered to VoiceOver as an action, for the first item of a page, which opens Shortcuts when held.
    var onShowShortcuts: (() -> Void)?
    let onRunItem: (InputSurfaceItem) -> Bool

    var body: some View {
        ToolbarMenuKey(
            title: item.label,
            fontSize: fontSize,
            width: width,
            height: height,
            touchInsets: touchInsets,
            verticalTouchPadding: verticalTouchPadding,
            isEnabled: isEnabled,
            accessibilityLabel: item.label,
            accessibilityHint: accessibilityHint,
            accessibilityIdentifier: accessibilityIdentifier,
            onShowShortcuts: isEnabled ? onShowShortcuts : nil,
            elements: { menuElements() }
        )
    }

    /// The menu's aliases in its order, each run of them between dividers a section of its own.
    private func menuElements() -> [UIMenuElement] {
        var sections: [[UIMenuElement]] = [[]]
        for (index, entry) in menu.entries.enumerated() {
            switch entry {
            case .alias(let alias):
                sections[sections.count - 1].append(action(alias, at: index))
            case .divider:
                sections.append([])
            }
        }
        guard sections.count > 1 else { return sections[0] }
        return sections.map { UIMenu(options: .displayInline, children: $0) }
    }

    private func action(_ alias: TmuxAlias, at index: Int) -> UIAction {
        let image = menu.showsIcons ? alias.symbol.flatMap { UIImage(systemName: $0) } : nil
        let entryItem = item.menuEntryItem(alias, at: index)
        let run = onRunItem
        let action = UIAction(title: alias.label, image: image) { _ in _ = run(entryItem) }
        action.accessibilityHint = alias.hint
        action.accessibilityIdentifier = "\(accessibilityIdentifier).entry.\(index)"
        return action
    }
}
