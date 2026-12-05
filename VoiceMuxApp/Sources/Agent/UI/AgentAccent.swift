import SwiftUI
import UIKit

/// The agent's accent: the theme's ANSI blue (Dracula's purple, Catppuccin's blue), so the agent's bubbles,
/// mic, highlights and orb wear the terminal's colours rather than the app's fixed system blue. Without a
/// theme in the environment it falls back to `VoiceMuxAccent`.
enum AgentAccent {
    /// The ANSI palette entry the accent is drawn from.
    static let paletteIndex = 4
    /// The palette entry the orb's warm half is drawn from (Dracula's pink).
    static let warmPaletteIndex = 5

    static let fill = AgentAccentStyle(.fill)
    /// Text and glyphs drawn on `fill`.
    static let onFill = AgentAccentStyle(.onFill)

    static func uiColor(_ role: AgentAccentStyle.Role, theme: TerminalTheme?) -> UIColor {
        guard let theme else {
            let theme = TerminalSettings.default.theme
            return role == .fill ? VoiceMuxAccent.uiColor(for: theme) : theme.accentInkUIColor
        }
        switch role {
        case .fill: return theme.paletteUIColor(paletteIndex)
        case .onFill: return theme.accentInkUIColor
        }
    }

    static func color(_ role: AgentAccentStyle.Role, theme: TerminalTheme?) -> Color {
        Color(uiColor: uiColor(role, theme: theme))
    }
}

struct AgentAccentStyle: ShapeStyle {
    enum Role: Sendable { case fill, onFill }

    let role: Role

    init(_ role: Role) { self.role = role }

    func resolve(in environment: EnvironmentValues) -> Color {
        AgentAccent.color(role, theme: environment.voicemuxAppTheme)
    }

    func color(for theme: TerminalTheme?) -> Color {
        AgentAccent.color(role, theme: theme)
    }
}
