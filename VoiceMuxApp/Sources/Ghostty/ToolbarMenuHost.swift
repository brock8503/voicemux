import SwiftUI
import UIKit

/// A toolbar key that opens a menu, as the history key and the alias menus draw it: its label in the toolbar keys'
/// font with a small chevron that turns up while the menu is open, VoiceOver reading "Open" then. The menu is
/// UIKit's (`ToolbarMenuHost`), which says when it opens and closes (SwiftUI's doesn't), built as it opens.
struct ToolbarMenuKey: View {
    let title: String
    var fontSize: CGFloat = GhosttyKeyboardChromeSizing.keyLabelFontSize
    let width: CGFloat
    var height: CGFloat = GhosttyKeyboardChromeSizing.dockButtonHeight
    /// Room either side that takes its touches: the gaps to its neighbours and the group's padding.
    var touchInsets: GhosttyTouchInsets = .zero
    var verticalTouchPadding: CGFloat = GhosttyKeyboardChromeSizing.controlGroupVerticalPadding
    let isEnabled: Bool
    let accessibilityLabel: String
    let accessibilityHint: String
    let accessibilityIdentifier: String
    /// Offered to VoiceOver as an action, for the first item of a page, which opens Shortcuts when held.
    var onShowShortcuts: (() -> Void)?
    /// The menu as it opens.
    let elements: @MainActor () -> [UIMenuElement]

    @State private var isOpen = false

    /// VoiceOver's value for the key while its menu is open.
    static let openValue = "Open"

    var body: some View {
        HStack(spacing: GhosttyKeyboardChromeSizing.toolbarMenuChevronSpacing) {
            Text(title)
                .font(VoiceMuxFont.fixed(fontSize, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(isOpen ? 180 : 0))
                .animation(.easeInOut(duration: 0.18), value: isOpen)
        }
        .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
        .frame(width: width, height: height)
        .padding(.vertical, verticalTouchPadding)
        .padding(.leading, touchInsets.leading)
        .padding(.trailing, touchInsets.trailing)
        .accessibilityHidden(true)
        .overlay {
            ToolbarMenuHost(
                elements: elements,
                isEnabled: isEnabled,
                accessibilityLabel: accessibilityLabel,
                accessibilityHint: accessibilityHint,
                accessibilityValue: isOpen ? Self.openValue : nil,
                accessibilityIdentifier: accessibilityIdentifier,
                onShowShortcuts: onShowShortcuts,
                onOpenChange: { isOpen = $0 }
            )
        }
        .opacity(isEnabled ? 1 : 0.42)
    }
}

/// A clear UIKit button over a toolbar key's label that opens its menu, built as it opens, and says when it opens
/// and closes.
struct ToolbarMenuHost: UIViewRepresentable {
    let elements: @MainActor () -> [UIMenuElement]
    let isEnabled: Bool
    let accessibilityLabel: String
    let accessibilityHint: String
    let accessibilityValue: String?
    let accessibilityIdentifier: String
    let onShowShortcuts: (() -> Void)?
    let onOpenChange: (Bool) -> Void

    func makeUIView(context: Context) -> MenuButton {
        let button = MenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        return button
    }

    func updateUIView(_ button: MenuButton, context: Context) {
        button.onOpenChange = onOpenChange
        let elements = elements
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { completion in
                MainActor.assumeIsolated { completion(elements()) }
            },
        ])
        button.isEnabled = isEnabled
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityHint = accessibilityHint
        button.accessibilityValue = accessibilityValue
        button.accessibilityIdentifier = accessibilityIdentifier
        button.accessibilityCustomActions = onShowShortcuts.map { show in
            [UIAccessibilityCustomAction(name: "Open Shortcuts") { _ in
                show()
                return true
            }]
        }
    }

    final class MenuButton: UIButton {
        var onOpenChange: ((Bool) -> Void)?

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            onOpenChange?(true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            onOpenChange?(false)
        }
    }
}
