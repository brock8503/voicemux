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

/// What a pane's Move reads from its field: W:P, tmux's window and pane numbers.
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
    /// window it is in now, or the window's pane list when the pane is gone. Nil when `level` is fine as it is.
    static func correctedLevel(
        _ level: TerminalNavigationMenuLevel,
        windows: [TerminalNavigationWindow],
        panes: (UUID) -> [TerminalNavigationPane]
    ) -> TerminalNavigationMenuLevel? {
        guard case .pane(let windowID, let paneID) = level,
              !panes(windowID).contains(where: { $0.id == paneID })
        else { return nil }
        if let home = windows.first(where: { window in panes(window.id).contains { $0.id == paneID } }) {
            return .pane(windowID: home.id, paneID: paneID)
        }
        return .panes(windowID: windowID)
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
