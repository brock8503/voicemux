import SwiftUI

/// The navigation menu's sizes and timings.
extension TerminalNavigationMenu {
    /// How long the menu waits on a move tmux neither makes nor refuses before it stops waiting.
    static let moveGiveUpDelay: Duration = .seconds(15)

    /// The menu's width in `available` points: 16 points clear of each side, at least 280 points (three tiles of a
    /// grid a row) and at most 340 (four), the share of a big phone's screen the menu took before it grew with the
    /// screen, which the user preferred.
    static func width(available: CGFloat) -> CGFloat {
        min(340, max(280, available - 32))
    }

    static let rowHeight: CGFloat = 58
    static let iconColumn: CGFloat = 48
    static let indicatorColumn: CGFloat = 16
    static let backingOpacity: CGFloat = 0.7

    /// The header's height, back link and title, which the rows' scroll height leaves room for.
    static let headerHeight: CGFloat = 52

    /// How far in from the menu's edge a header button takes taps: well past its glyph, so a thumb that lands
    /// beside or below the glyph still hits it.
    static let headerButtonWidth: CGFloat = 64
}
