import SwiftUI
import UIKit

/// How bad a problem is, and its colour in the theme on screen: an error is the theme's red (palette 1), a
/// warning its yellow (palette 3), progress the secondary ink. Never the system's red, orange or blue, except
/// where no theme is in the environment.
enum ErrorSeverity: Sendable, ShapeStyle {
    /// It doesn't work.
    case error
    /// It works, with a problem, or needs an OK.
    case warning
    /// Connecting, reconnecting.
    case progress

    /// Glyphs, edges and tints read at this on the theme's page, rows and Home's rows: WCAG's bar for graphics.
    static let graphicContrast = 3.0
    /// Words in a severity's colour (a field's validation line) read at WCAG's bar for text.
    static let textContrast = AgentCaptionInk.minimumContrast

    /// The severity's colour for words: `uiColor`, darkened or lightened further where it reads below 4.5:1.
    var text: ErrorSeverityText { ErrorSeverityText(severity: self) }

    var systemImage: String {
        switch self {
        case .error: "exclamationmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .progress: "arrow.clockwise"
        }
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        color(for: environment.voicemuxAppTheme)
    }

    func color(for theme: TerminalTheme?) -> Color {
        Color(uiColor: uiColor(for: theme))
    }

    /// The palette entry, darkened (light themes) or lightened (dark ones) in small steps until it reads on every
    /// surface; a palette whose red or yellow already reads is used as it is.
    func uiColor(for theme: TerminalTheme?) -> UIColor {
        legible(for: theme, at: Self.graphicContrast)
    }

    func textUIColor(for theme: TerminalTheme?) -> UIColor {
        legible(for: theme, at: Self.textContrast)
    }

    private func legible(for theme: TerminalTheme?, at minimum: Double) -> UIColor {
        guard let theme else { return systemColor }
        let index: Int
        switch self {
        case .error: index = 1
        case .warning: index = 3
        case .progress: return VoiceMuxAppPalette.sectionHeader.uiColor(for: theme)
        }
        let hex = theme.paletteHex(index)
        let standard = Self.legible(hex, on: Self.surfaces(of: theme, high: false), in: theme, at: minimum)
        let high = VoiceMuxContrast.highContrastMinimum(for: minimum)
        return VoiceMuxContrast.dynamic(
            standard: standard, high: Self.legible(hex, on: Self.surfaces(of: theme, high: true), in: theme, at: high)
        )
    }

    /// `hex`, darkened (light themes) or lightened (dark ones) in small steps until it reads at `minimum` on every
    /// one of `surfaces`; the theme's foreground if no step does. Lightness alone moves, in OKLab, so a darkened
    /// yellow is still yellow rather than the text's grey. Badges draw their tones and words through it too.
    static func legible(_ hex: UInt32, on surfaces: [UIColor], in theme: TerminalTheme, at minimum: Double) -> UIColor {
        var lab = OKLab(hex: hex)
        let step = theme.isLight ? -0.02 : 0.02
        for _ in 0...40 {
            let candidate = UIColor(voicemuxHex: lab.hex)
            if surfaces.allSatisfy({ AgentCaptionInk.contrastRatio(candidate, $0) >= minimum }) { return candidate }
            lab.l = min(1, max(0, lab.l + step))
        }
        return UIColor(voicemuxHex: theme.terminalForegroundHex)
    }

    /// The opaque surfaces errors are drawn on: the page, a row, Home's darker row; `high` while Increase Contrast
    /// is on, when rows stand further from the page.
    static func surfaces(of theme: TerminalTheme, high: Bool = false) -> [UIColor] {
        let page = theme.terminalBackgroundUIColor
        return [
            page,
            VoiceMuxAppPalette.rowSurface.uiColor(for: theme, high: high).composited(over: page),
            VoiceMuxAppPalette.homeRowSurface.uiColor(for: theme, high: high).composited(over: page)
        ]
    }

    private var systemColor: UIColor {
        switch self {
        case .error: .systemRed
        // System yellow is unreadable on a light page; orange is the system's warning there.
        case .warning: .systemOrange
        case .progress: .secondaryLabel
        }
    }
}

/// A severity's colour for words, as a style: `ErrorSeverity.error.text`.
struct ErrorSeverityText: ShapeStyle {
    let severity: ErrorSeverity

    func resolve(in environment: EnvironmentValues) -> Color {
        Color(uiColor: severity.textUIColor(for: environment.voicemuxAppTheme))
    }
}

extension TerminalDisconnectReason {
    /// A routine stop (offline, an ended session, a check that timed out, a key seen for the first time) is a
    /// warning; everything else, a changed host key above all, is an error.
    var severity: ErrorSeverity {
        if let challenge = hostKeyChallenge { return challenge.kind == .changed ? .error : .warning }
        switch kind {
        case .serverUnreachable where isOffline: return .warning
        case .sessionEnded, .verificationExpired, .userClosed: return .warning
        default: return .error
        }
    }
}
