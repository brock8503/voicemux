import UIKit

extension TerminalTheme {
    /// The outline of the focused pane, where a window has more than one: the accent, but for Latte, whose blue
    /// reads as a bright streak through the glass over the terminal, its quiet grey (overlay0), as quiet as
    /// Dracula's purple reads on its dark background.
    var paneFocusHex: UInt32 {
        switch self {
        case .voicemuxLight:
            0x9CA0B0
        case .ghosttyDefault, .voicemuxDark, .dracula:
            accentHex
        }
    }
}

extension VoiceMuxAccent {
    /// The focused pane's outline in the theme the app shows.
    static var uiPaneFocus: UIColor { paneFocusUIColor(for: theme) }

    /// `TerminalTheme.paneFocusHex`, for the pane lines' focus ink.
    nonisolated static func paneFocusUIColor(for theme: TerminalTheme) -> UIColor {
        let hex = theme.paneFocusHex
        return UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
