import SwiftUI
import UIKit

/// What the toolbar's history menu reads: the session's cache, its server's name for the header, and the pane it's
/// for, the one the active window is on.
@MainActor
struct ShellHistorySource {
    let cache: ShellHistoryCache
    let serverName: String
    let focusedPane: @MainActor () -> TmuxPaneID?
}

/// The toolbar's shell history key, "hist ▾", in the alias menus' style (`InputSurfaceMenuButton`), its chevron
/// turning up while the menu is open. Its menu is the focused pane's last commands under a "bash · devbox · last
/// 50" header, oldest at the top so the newest sits nearest the key. The menu is UIKit's, which says when it opens
/// and closes (SwiftUI's doesn't), and is built as it opens from what the cache holds; the cache reads the pane
/// ahead, when the key appears, when the focused pane changes, as the menu opens, and again while the key shows,
/// once what it read is stale or didn't come.
struct ShellHistoryMenuButton: View {
    let item: InputSurfaceItem
    @ObservedObject var cache: ShellHistoryCache
    let pane: TmuxPaneID?
    let serverName: String
    let accessibilityIdentifier: String
    let accessibilityHint: String
    var fontSize: CGFloat = GhosttyKeyboardChromeSizing.keyLabelFontSize
    let width: CGFloat
    var height: CGFloat = GhosttyKeyboardChromeSizing.dockButtonHeight
    /// Room either side that takes its touches, as `InputSurfaceMenuButton`'s does.
    var touchInsets: GhosttyTouchInsets = .zero
    var verticalTouchPadding: CGFloat = GhosttyKeyboardChromeSizing.controlGroupVerticalPadding
    let isEnabled: Bool
    /// Offered to VoiceOver as an action, for the first item of a page, which opens Shortcuts when held.
    var onShowShortcuts: (() -> Void)?
    /// Puts the picked command where it goes, without Enter.
    let onPick: (String) -> Void

    @State private var isOpen = false

    static let loadingTitle = "Loading history…"
    static let notAShellTitle = "No shell at this pane's prompt"
    static let failedTitle = "Couldn't read the history"
    static let emptyTitle = "No history yet"
    /// VoiceOver's value for the key while its menu is open.
    static let openValue = "Open"

    var body: some View {
        HStack(spacing: GhosttyKeyboardChromeSizing.toolbarMenuChevronSpacing) {
            Text(item.label)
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
            ShellHistoryMenuHost(
                elements: { menuElements() },
                isEnabled: isEnabled,
                accessibilityLabel: TerminalToolbarKey.history.settingsTitle,
                accessibilityHint: accessibilityHint,
                accessibilityValue: isOpen ? Self.openValue : nil,
                accessibilityIdentifier: accessibilityIdentifier,
                onShowShortcuts: onShowShortcuts,
                onOpenChange: { isOpen = $0 }
            )
        }
        .opacity(isEnabled ? 1 : 0.42)
        // While the key shows, its pane's history is kept current, so the menu has it when it opens.
        .task(id: pane) {
            guard let pane else { return }
            while !Task.isCancelled {
                cache.prefetch(pane)
                try? await Task.sleep(for: cache.nextPrefetch(pane))
            }
        }
    }

    /// The menu as it opens: the commands under the header, or one line saying why there are none.
    private func menuElements() -> [UIMenuElement] {
        if let pane { cache.prefetch(pane) }
        switch pane.map(cache.state(for:)) ?? .unavailable(.notAShell) {
        case .loading:
            return [Self.note(Self.loadingTitle)]
        case .unavailable(.notAShell):
            return [Self.note(Self.notAShellTitle)]
        case .unavailable(.failed):
            return [Self.note(Self.failedTitle)]
        case .loaded(let history) where history.entries.isEmpty:
            return [Self.note(Self.emptyTitle)]
        case .loaded(let history):
            let pick = onPick
            // Newest first in the history; listed the other way so the newest is nearest the key.
            let commands = history.entries.reversed().map { command in
                UIAction(title: Self.menuTitle(command)) { _ in pick(command) }
            }
            let header = ShellHistory.header(shell: history.shell, serverName: serverName, limit: cache.historyLimit)
            return [UIMenu(title: header, options: .displayInline, children: commands)]
        }
    }

    private static func note(_ title: String) -> UIAction {
        UIAction(title: title, attributes: .disabled) { _ in }
    }

    /// A command of several lines shows its first, marked as going on.
    static func menuTitle(_ command: String) -> String {
        guard let newline = command.firstIndex(of: "\n") else { return command }
        return String(command[..<newline]) + " …"
    }
}

/// A clear UIKit button over the key's label that opens its menu, built as it opens, and says when it opens and
/// closes.
private struct ShellHistoryMenuHost: UIViewRepresentable {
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
