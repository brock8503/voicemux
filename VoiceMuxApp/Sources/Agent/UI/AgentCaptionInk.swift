import SwiftUI
import UIKit

/// Colours for the agent's small status, chip and tool card text, kept legible in every theme.
///
/// Each tone starts as the colour it stands for (a palette entry, the accent, or the secondary text colour)
/// and, where that falls short of `minimumContrast` against what it sits on, is moved toward the theme's
/// foreground until it doesn't. Latte's green, yellow and teal need this.
enum AgentCaptionInk {
    /// WCAG AA for small text.
    static let minimumContrast = 4.5

    enum Tone: Hashable {
        /// The secondary text colour, `VoiceMuxAppPalette.sectionHeader`.
        case secondary
        /// `AgentAccent.fill`.
        case accent
        /// An ANSI palette entry of the theme.
        case palette(Int)
    }

    enum Surface: Hashable {
        /// The drawer's background, under the context chips.
        case drawer
        /// `VoiceMuxAppPalette.rowSurface`, under the drawer's status pill.
        case pill
        /// A tool card, with a status pill's tint of `tint` over it when there is one.
        case toolCard(tint: Tone?)
        /// The voice screen at the heart of its glow, the accent at `AgentVoiceView.glowOpacity` over the page.
        case voiceGlow
    }

    static func color(_ tone: Tone, on surface: Surface, theme: TerminalTheme?) -> Color {
        Color(uiColor: uiColor(tone, on: surface, theme: theme))
    }

    /// `tone` on `surface`, at `minimumContrast` or better.
    static func uiColor(_ tone: Tone, on surface: Surface, theme: TerminalTheme?) -> UIColor {
        let theme = theme ?? TerminalSettings.default.theme
        let background = surfaceColor(surface, theme: theme)
        return legible(rawColor(tone, over: background, theme: theme), on: background, toward: foreground(theme))
    }

    /// Text on a fill of palette entry `index` (the approval card's confirm button, the highlight's tag): the
    /// theme's background colour, moved toward black or white, whichever stands out more on the fill, until it
    /// reaches `minimumContrast`.
    /// White, or dark ink toward the theme's background, on palette entry `index`, whichever reads at
    /// `minimumContrast`; the accent's ink (`TerminalTheme.accentInkUIColor`) is entry 4's.
    static func inkOnPalette(_ index: Int, theme: TerminalTheme?) -> UIColor {
        let theme = theme ?? TerminalSettings.default.theme
        let fill = theme.paletteUIColor(index)
        let toward: UIColor = contrastRatio(.black, fill) >= contrastRatio(.white, fill) ? .black : .white
        return legible(theme.terminalBackgroundUIColor, on: fill, toward: toward)
    }

    /// The opaque colour of `surface`.
    static func surfaceColor(_ surface: Surface, theme: TerminalTheme) -> UIColor {
        let background = theme.terminalBackgroundUIColor
        switch surface {
        case .drawer:
            return background
        case .pill:
            return VoiceMuxAppPalette.rowSurface.uiColor(for: theme).composited(over: background)
        case .voiceGlow:
            return AgentAccent.uiColor(.fill, theme: theme).withAlphaComponent(AgentVoiceView.glowOpacity)
                .composited(over: background)
        case .toolCard(let tint):
            let card = VoiceMuxAppPalette.rowIconSurface.uiColor(for: theme).composited(over: background)
            guard let tint else { return card }
            return rawColor(tint, over: card, theme: theme).withAlphaComponent(0.15).composited(over: card)
        }
    }

    /// `tone` as it is before any adjustment, made opaque over `background`.
    static func rawColor(_ tone: Tone, over background: UIColor, theme: TerminalTheme) -> UIColor {
        switch tone {
        case .secondary:
            return VoiceMuxAppPalette.sectionHeader.uiColor(for: theme).composited(over: background)
        case .accent:
            return AgentAccent.uiColor(.fill, theme: theme)
        case .palette(let index):
            return theme.paletteUIColor(index)
        }
    }

    /// `ink` moved toward `target` in small steps until it reaches `minimumContrast` on `background`; black or
    /// white, whichever stands out more, when even `target` doesn't.
    static func legible(_ ink: UIColor, on background: UIColor, toward target: UIColor) -> UIColor {
        for step in 0...20 {
            let candidate = ink.blended(toward: target, fraction: CGFloat(step) / 20)
            if contrastRatio(candidate, background) >= minimumContrast { return candidate }
        }
        let black = contrastRatio(.black, background), white = contrastRatio(.white, background)
        return black >= white ? .black : .white
    }

    /// The WCAG contrast ratio of two opaque colours, from 1 to 21.
    static func contrastRatio(_ first: UIColor, _ second: UIColor) -> Double {
        let a = relativeLuminance(first), b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// WCAG relative luminance of an opaque sRGB colour.
    static func relativeLuminance(_ color: UIColor) -> Double {
        let (r, g, b, _) = color.rgba
        func linear(_ channel: CGFloat) -> Double {
            let c = Double(channel)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static func foreground(_ theme: TerminalTheme) -> UIColor {
        UIColor(voicemuxHex: theme.terminalForegroundHex)
    }
}

extension UIColor {
    var rgba: (CGFloat, CGFloat, CGFloat, CGFloat) {
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        if !getRed(&r, green: &g, blue: &b, alpha: &a) {
            var white: CGFloat = 0
            getWhite(&white, alpha: &a)
            (r, g, b) = (white, white, white)
        }
        return (r, g, b, a)
    }

    /// This colour drawn over the opaque `base`.
    func composited(over base: UIColor) -> UIColor {
        let (r, g, b, a) = rgba
        let (br, bg, bb, _) = base.rgba
        return UIColor(red: r * a + br * (1 - a), green: g * a + bg * (1 - a), blue: b * a + bb * (1 - a), alpha: 1)
    }

    func blended(toward other: UIColor, fraction: CGFloat) -> UIColor {
        let (r1, g1, b1, _) = rgba
        let (r2, g2, b2, _) = other.rgba
        return UIColor(
            red: r1 + (r2 - r1) * fraction,
            green: g1 + (g2 - g1) * fraction,
            blue: b1 + (b2 - b1) * fraction,
            alpha: 1
        )
    }
}

extension TerminalTheme {
    /// Text and glyphs on the accent fill, for every accent button and bubble: white where white reads at 4.5:1
    /// on it (Latte's blue), else dark ink (Dracula's purple, Mocha's and Ghostty's blues, where white reads at 2
    /// to 2.7:1).
    var accentInkUIColor: UIColor {
        AgentCaptionInk.inkOnPalette(AgentAccent.paletteIndex, theme: self)
    }
}
