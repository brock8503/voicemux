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

/// The toolbar's shell history key, "hist ▾", a `ToolbarMenuKey` as the alias menus are, its chevron turning up
/// while the menu is open. Its menu is the focused pane's last commands under a "bash · devbox · last 50" header,
/// oldest at the top so the newest sits nearest the key. The menu is built as it opens from what the cache holds,
/// at once; opening it reads the pane again, and what that read finds replaces the open menu in place. The toolbar
/// keeps the pane read ahead (`ShellHistoryCache.follow`), so the key shows only once there are commands to list.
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

    static let loadingTitle = "Loading history…"
    static let notAShellTitle = "No shell at this pane's prompt"
    static let failedTitle = "Couldn't read the history"
    static let emptyTitle = "No history yet"

    var body: some View {
        ToolbarMenuKey(
            title: item.label,
            fontSize: fontSize,
            width: width,
            height: height,
            touchInsets: touchInsets,
            verticalTouchPadding: verticalTouchPadding,
            isEnabled: isEnabled,
            accessibilityLabel: TerminalToolbarKey.history.settingsTitle,
            accessibilityHint: accessibilityHint,
            accessibilityIdentifier: accessibilityIdentifier,
            onShowShortcuts: onShowShortcuts,
            elements: { menuElements() },
            contentVersion: pane.map(cache.version(for:)) ?? 0,
            onOpen: { if let pane { cache.refresh(pane) } },
            // The newest command nearest the key, and the menu opening on it; scrolling away from the key goes
            // back in time.
            elementOrder: .priority
        )
    }

    /// How many of the newest commands show at the top level; the older ones are under `olderTitle`.
    static let shownCommands = 10
    static let olderTitle = "Older"

    /// The menu as it opens, and as a read while it's open finds more: the commands under the header, or one line
    /// saying why there are none.
    private func menuElements() -> [UIMenuElement] {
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
            // Newest first, as the history has them: UIKit puts the first nearest the key (`.priority`). The newest
            // few show under the header, and the rest under Older, so the menu opens on the newest with the header
            // in view rather than scrolled away from it (UIKit shows about a dozen rows before it scrolls).
            func action(_ command: String) -> UIAction {
                Self.styled(UIAction(title: Self.menuTitle(command)) { _ in pick(command) })
            }
            var commands: [UIMenuElement] = history.entries.prefix(Self.shownCommands).map(action)
            if history.entries.count > Self.shownCommands {
                commands.append(UIMenu(
                    title: Self.olderTitle, image: UIImage(systemName: "clock.arrow.circlepath"),
                    // The submenu opens down from its row but takes the menu's upward order, which would put its
                    // oldest at the top: listed oldest first, its newest come out on top.
                    children: history.entries.dropFirst(Self.shownCommands).reversed().map(action)
                ))
            }
            let header = ShellHistory.header(shell: history.shell, serverName: serverName, limit: cache.historyLimit)
            return [UIMenu(title: header, options: .displayInline, children: commands)]
        }
    }

    /// A command's row in the terminal's face at footnote size, so more of it fits on each of its two lines, cut in
    /// the middle when it's longer, keeping its start and its end. UIKit's menus take no font, so the row's title is
    /// given as attributed text through `attributedTitle`, when the action has it; without it the row keeps the
    /// menu's own font.
    static func styled(_ action: UIAction) -> UIAction {
        guard action.responds(to: NSSelectorFromString("setAttributedTitle:")) else { return action }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let title = NSAttributedString(
            string: action.title,
            attributes: [.font: VoiceMuxFont.uiFont(.footnote), .paragraphStyle: paragraph]
        )
        action.setValue(title, forKey: "attributedTitle")
        return action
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
