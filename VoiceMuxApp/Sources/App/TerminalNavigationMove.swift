import Foundation

/// The pane a moved pane joins beside, in the window it joins.
struct TerminalNavigationPaneMoveTarget: Equatable {
    let windowID: UUID
    let paneID: UUID
}

/// A pane on its way to another window: where it came from, where it was sent, and how many refused moves tmux
/// had reported when it was sent, so a later one is this move's.
struct TerminalNavigationPendingPaneMove: Equatable {
    let paneID: UUID
    let sourceWindowID: UUID
    let targetWindowID: UUID
    let failuresAtRequest: Int
}

/// Where a window's Move sends it: to a number no window has, or into the place of the window that has it.
enum TerminalNavigationWindowMove: Equatable {
    case toIndex(Int)
    case swap(with: UUID)
}

/// What a pane's Move reads from its field: W:P, tmux's window and pane numbers; and a window's, N.
enum TerminalNavigationMove {
    /// What the menu does about a pane it sent to another window, while it shows that window's panes.
    enum PendingStep: Equatable {
        /// The pane is in its new window: show its grid there.
        case openGrid
        /// Not there yet: keep showing the target window's panes.
        case wait
        /// tmux refused the move: back to the pane's grid in its own window, where Move came from.
        case returnToSource
        /// Neither arrived nor refused in the time allowed: stop waiting, and stay.
        case giveUp
    }

    /// The step for `pending`, with `failures` refused moves reported so far and the topology `panes` reads. A pane
    /// in its new window opens there, even late; a refusal reported since the request sends the menu back; past
    /// `isExpired` the menu stops waiting.
    static func pendingStep(
        _ pending: TerminalNavigationPendingPaneMove,
        failures: Int,
        isExpired: Bool,
        panes: (UUID) -> [TerminalNavigationPane]
    ) -> PendingStep {
        if panes(pending.targetWindowID).contains(where: { $0.id == pending.paneID }) { return .openGrid }
        if failures > pending.failuresAtRequest { return .returnToSource }
        return isExpired ? .giveUp : .wait
    }

    /// Where the menu belongs when it shows the grid of a pane that isn't in that window: the pane's grid in the
    /// window it is in now, or the window's pane list when the pane is gone. A window's grid, its layouts, or its pane
    /// list goes back to the windows once the window is gone, as closing a window's last pane takes the window too.
    /// Nil when `level` is fine as it is.
    static func correctedLevel(
        _ level: TerminalNavigationMenuLevel,
        windows: [TerminalNavigationWindow],
        panes: (UUID) -> [TerminalNavigationPane]
    ) -> TerminalNavigationMenuLevel? {
        switch level {
        case .window(let windowID, _), .layout(let windowID, _), .panes(let windowID):
            return windows.contains(where: { $0.id == windowID }) ? nil : .windows
        default:
            break
        }
        guard case .pane(let windowID, let paneID) = level,
              !panes(windowID).contains(where: { $0.id == paneID })
        else { return nil }
        if let home = windows.first(where: { window in panes(window.id).contains { $0.id == paneID } }) {
            return .pane(windowID: home.id, paneID: paneID)
        }
        return windows.contains(where: { $0.id == windowID }) ? .panes(windowID: windowID) : .windows
    }

    /// The window and pane numbers in `text`: "W:P" or "W.P", digits only, around any whitespace. Nil for anything
    /// else.
    static func paneAddress(_ text: String) -> (window: Int, pane: Int)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: trimmed.contains(":") ? ":" : ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let window = Int(parts[0]), let pane = Int(parts[1])
        else { return nil }
        return (window, pane)
    }

    /// The pane `text` names, when it exists and isn't `paneID` itself; nil leaves Move off.
    static func paneTarget(
        _ text: String,
        moving paneID: UUID,
        windows: [TerminalNavigationWindow],
        panes: (UUID) -> [TerminalNavigationPane]
    ) -> TerminalNavigationPaneMoveTarget? {
        guard let address = paneAddress(text),
              let window = windows.first(where: { $0.index == address.window }),
              let pane = panes(window.id).first(where: { $0.index == address.pane }),
              pane.id != paneID
        else { return nil }
        return TerminalNavigationPaneMoveTarget(windowID: window.id, paneID: pane.id)
    }

    /// The window number in `text`: digits only, around any whitespace. Nil for anything else.
    static func windowIndex(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(trimmed)
    }

    /// Where window `windowID` goes for the number in `text`: there, if no window has it, or into the place of the
    /// window that does. Nil, leaving Move off, for its own number, for no number, or while its own isn't known.
    static func windowTarget(
        _ text: String,
        moving windowID: UUID,
        windows: [TerminalNavigationWindow]
    ) -> TerminalNavigationWindowMove? {
        guard let index = windowIndex(text),
              let own = windows.first(where: { $0.id == windowID })?.index,
              index != own
        else { return nil }
        if let other = windows.first(where: { $0.index == index }) { return .swap(with: other.id) }
        return .toIndex(index)
    }

    /// Whether `paneID` has another pane to join: one W:P can name, in any window.
    static func canMove(
        _ paneID: UUID,
        windows: [TerminalNavigationWindow],
        panes: (UUID) -> [TerminalNavigationPane]
    ) -> Bool {
        windows.contains { window in
            window.index != nil && panes(window.id).contains { $0.id != paneID && $0.index != nil }
        }
    }
}
