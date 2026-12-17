import Foundation

extension TerminalNavigationMenuLevel {
    /// The part of the location title tinted while the menu shows this level: the part whose own menu this level
    /// is, so Back from a part's menu tints the part one level up. `source` (the part that opened the menu) keeps
    /// its tint while the menu is still at `sourceLevel`, the level it opened at: the navigation button's Windows
    /// tints no part. Servers, and another window's panes, stand for no part of the title.
    func titlePart(
        keeping source: GhosttyLocationTitlePart?,
        openedAt sourceLevel: TerminalNavigationMenuLevel?,
        currentWindowID: UUID?
    ) -> GhosttyLocationTitlePart? {
        if self == sourceLevel { return source }
        switch self {
        case .servers, .history:
            return nil
        case .sessions, .session:
            return .session
        case .windows, .window, .layout:
            return .window
        case .panes(let windowID), .pane(let windowID, _):
            return windowID == currentWindowID ? .pane : nil
        }
    }
}
