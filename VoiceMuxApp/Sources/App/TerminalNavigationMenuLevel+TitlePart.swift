import Foundation

extension TerminalNavigationMenuLevel {
    /// The part of the location title tinted while the menu shows this level: the part whose own menu this level
    /// is, so Back from a part's menu tints the part one level up. `source` (the part that opened the menu) keeps
    /// its tint while the menu is still at `sourceLevel`, the level it opened at: the navigation button's Windows
    /// tints no part. Servers, and another window's panes, actions or layouts, stand for no part of the title, which
    /// names the window on screen.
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
        case .windows:
            return .window
        case .window(let windowID, _), .layout(let windowID, _):
            return windowID == currentWindowID ? .window : nil
        case .panes(let windowID), .pane(let windowID, _):
            return windowID == currentWindowID ? .pane : nil
        }
    }
}
