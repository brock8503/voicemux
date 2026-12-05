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
/// oldest at the top so the newest sits nearest the key. The menu is built as it opens from what the cache holds;
/// the cache reads the pane ahead, when the key appears, when the focused pane changes, as the menu opens, and
/// again while the key shows, once what it read is stale or didn't come.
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
            elements: { menuElements() }
        )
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
