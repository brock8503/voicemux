import SwiftUI

/// A toolbar item that opens a tmux menu (`@voicemux-menu-<name>`): its label in the toolbar keys' font with a
/// small chevron, and a dropdown of the menu's aliases in the order the menu lists them. An entry shows its symbol
/// only when every entry has one. Tapping an entry runs that alias through `onRunItem`, the toolbar's own path.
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
        Menu {
            ForEach(Array(menu.entries.enumerated()), id: \.offset) { index, entry in
                switch entry {
                case .alias(let alias):
                    Button {
                        _ = onRunItem(item.menuEntryItem(alias, at: index))
                    } label: {
                        if menu.showsIcons, let symbol = alias.symbol {
                            Label(alias.label, systemImage: symbol)
                        } else {
                            Text(alias.label)
                        }
                    }
                    .accessibilityLabel(alias.label)
                    .accessibilityHint(alias.hint ?? "")
                    .accessibilityIdentifier("\(accessibilityIdentifier).entry.\(index)")
                case .divider:
                    Divider()
                }
            }
        } label: {
            HStack(spacing: GhosttyKeyboardChromeSizing.toolbarMenuChevronSpacing) {
                Text(item.label)
                    .font(VoiceMuxFont.fixed(fontSize, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
            .frame(width: width, height: height)
            .padding(.vertical, verticalTouchPadding)
            .padding(.leading, touchInsets.leading)
            .padding(.trailing, touchInsets.trailing)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .tint(GhosttyPhoneChromePalette.chromeForeground)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
        .accessibilityLabel(item.label)
        .accessibilityHint(accessibilityHint)
        .accessibilityIdentifier(accessibilityIdentifier)
        .accessibilityActions {
            if isEnabled, let onShowShortcuts {
                Button("Open Shortcuts", action: onShowShortcuts)
            }
        }
    }
}
