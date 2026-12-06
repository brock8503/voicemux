import SwiftUI
import UIKit

/// A toolbar key that opens a menu, as the history key and the alias menus draw it: its label in the toolbar keys'
/// font with a small chevron that turns up while the menu is open, VoiceOver reading "Open" then. The menu is
/// UIKit's (`ToolbarMenuHost`), which says when it opens and closes (SwiftUI's doesn't), built as it opens; or, given
/// a `panel`, our own panel above the key (`ToolbarPanelHost`).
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
    var elements: @MainActor () -> [UIMenuElement] = { [] }
    /// A panel of our own to open in place of the menu, given the way to close it.
    var panel: (@MainActor (_ dismiss: @escaping () -> Void) -> AnyView)?
    /// What the menu shows, as a number that goes up when it changes: an open menu is rebuilt in place then.
    var contentVersion = 0
    /// The menu is opening.
    var onOpen: (() -> Void)?
    /// How UIKit orders the menu's elements: `.fixed` keeps them as listed; `.priority` puts the first nearest the
    /// key, whichever way the menu opens.
    var elementOrder: UIContextMenuConfiguration.ElementOrder = .fixed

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
            if let panel {
                ToolbarPanelHost(
                    panel: panel,
                    isEnabled: isEnabled,
                    accessibilityLabel: accessibilityLabel,
                    accessibilityHint: accessibilityHint,
                    accessibilityValue: isOpen ? Self.openValue : nil,
                    accessibilityIdentifier: accessibilityIdentifier,
                    onShowShortcuts: onShowShortcuts,
                    onOpenChange: onOpenChange
                )
            } else {
                menuHost
            }
        }
        .opacity(isEnabled ? 1 : 0.42)
    }

    private var menuHost: some View {
        ToolbarMenuHost(
            elements: elements,
            isEnabled: isEnabled,
            accessibilityLabel: accessibilityLabel,
            accessibilityHint: accessibilityHint,
            accessibilityValue: isOpen ? Self.openValue : nil,
            accessibilityIdentifier: accessibilityIdentifier,
            onShowShortcuts: onShowShortcuts,
            contentVersion: contentVersion,
            elementOrder: elementOrder,
            onOpenChange: onOpenChange
        )
    }

    private func onOpenChange(_ open: Bool) {
        isOpen = open
        if open { onOpen?() }
    }
}

/// A clear UIKit button over a toolbar key's label that opens its menu, built as it opens, and says when it opens
/// and closes. While it is open, a new `contentVersion` rebuilds it in place (`updateVisibleMenu`), so what was
/// read while it opened shows without closing it.
struct ToolbarMenuHost: UIViewRepresentable {
    let elements: @MainActor () -> [UIMenuElement]
    let isEnabled: Bool
    let accessibilityLabel: String
    let accessibilityHint: String
    let accessibilityValue: String?
    let accessibilityIdentifier: String
    let onShowShortcuts: (() -> Void)?
    var contentVersion = 0
    var elementOrder: UIContextMenuConfiguration.ElementOrder = .fixed
    let onOpenChange: (Bool) -> Void

    func makeUIView(context: Context) -> MenuButton {
        let button = MenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = elementOrder
        return button
    }

    func updateUIView(_ button: MenuButton, context: Context) {
        button.onOpenChange = onOpenChange
        if button.preferredMenuElementOrder != elementOrder { button.preferredMenuElementOrder = elementOrder }
        let elements = elements
        let version = contentVersion
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak button] completion in
                MainActor.assumeIsolated {
                    button?.shownVersion = version
                    completion(elements())
                }
            },
        ])
        if button.isMenuOpen, button.shownVersion != version {
            button.shownVersion = version
            button.contextMenuInteraction?.updateVisibleMenu { visible in
                visible.replacingChildren(elements())
            }
        }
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
        /// Whether its menu is on screen.
        private(set) var isMenuOpen = false
        /// The `contentVersion` the menu on screen was built from.
        var shownVersion = 0

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            isMenuOpen = true
            onOpenChange?(true)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            isMenuOpen = false
            onOpenChange?(false)
        }
    }
}
