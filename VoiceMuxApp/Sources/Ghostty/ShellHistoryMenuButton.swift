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
/// while its list is open. The list is a panel of our own (`ShellHistoryPanel`) standing on the key, most of the
/// screen wide: the focused pane's last commands under a "zsh · devbox · last 50" header, oldest at the top so the
/// newest sits nearest the key, and it opens on the newest. Opening it reads the pane again, and what that read
/// finds shows in the open list. The toolbar keeps the pane read ahead (`ShellHistoryCache.follow`), so the key shows
/// only once there are commands to list.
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
            panel: { [cache, pane, serverName, onPick] dismiss in
                AnyView(ShellHistoryPanel(
                    cache: cache, pane: pane, serverName: serverName, onPick: onPick, dismiss: dismiss
                ))
            },
            onOpen: { if let pane { cache.refresh(pane) } }
        )
    }

    /// A command of several lines shows its first, marked as going on.
    static func menuTitle(_ command: String) -> String {
        guard let newline = command.firstIndex(of: "\n") else { return command }
        return String(command[..<newline]) + " …"
    }
}

/// The hist key's list: the pane's commands in the terminal's face at footnote size, each on at most two lines and
/// cut in the middle past them, under the shell and server in the same face a step smaller. The newest is at the
/// bottom, nearest the key, and the list opens there; scrolling up goes back in time. A tap puts the command where
/// it goes, without Enter. With nothing to list, one line says why.
struct ShellHistoryPanel: View {
    @ObservedObject var cache: ShellHistoryCache
    let pane: TmuxPaneID?
    let serverName: String
    let onPick: (String) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch pane.map(cache.state(for:)) ?? .unavailable(.notAShell) {
            case .loading:
                note(ShellHistoryMenuButton.loadingTitle)
            case .unavailable(.notAShell):
                note(ShellHistoryMenuButton.notAShellTitle)
            case .unavailable(.failed):
                note(ShellHistoryMenuButton.failedTitle)
            case .loaded(let history) where history.entries.isEmpty:
                note(ShellHistoryMenuButton.emptyTitle)
            case .loaded(let history):
                Text(ShellHistory.header(shell: history.shell, serverName: serverName, limit: cache.historyLimit))
                    .font(VoiceMuxFont.caption)
                    .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(ToolbarPanelOverlay.swipeDown(dismiss))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("terminal.shell-history.header")
                // The rows as they are when they fit; scrolling, opened on the newest, when they don't.
                ViewThatFits(in: .vertical) {
                    rows(history.entries)
                    ScrollView {
                        rows(history.entries)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .padding(.bottom, 6)
        .toolbarPanelSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.shell-history.panel")
    }

    /// Oldest at the top, newest at the bottom; numbered newest first.
    private func rows(_ entries: [String]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()).reversed(), id: \.element) { index, command in
                Button {
                    Haptic.tap()
                    dismiss()
                    onPick(command)
                } label: {
                    Text(ShellHistoryMenuButton.menuTitle(command))
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(GhosttyPhoneChromePalette.chromeForeground)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ShellHistoryRowStyle())
                .accessibilityHint("Puts it at the prompt without running it")
                .accessibilityIdentifier("terminal.shell-history.entry.\(index)")
            }
        }
    }

    private func note(_ title: String) -> some View {
        Text(title)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("terminal.shell-history.note")
    }
}

/// A row lit while pressed, as the toolbar's buttons are.
private struct ShellHistoryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? GhosttyPhoneChromePalette.toolbarButtonPressedFill : .clear)
    }
}
