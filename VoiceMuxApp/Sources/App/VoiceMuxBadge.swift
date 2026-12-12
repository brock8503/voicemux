import SwiftUI
import UIKit

/// The one badge (the controls audit's P13): a short word, caption semibold, in a capsule of its tone at 18%. Its
/// words read at 4.5:1 on that capsule over the page, a row and Home's row in every built-in theme. A dot and a word
/// for a status (a server's state, the terminal's runtime) is a status line, not a badge.
struct VoiceMuxBadge: View {
    enum Tone: CaseIterable, Sendable {
        /// Marks one item among its peers: "This build".
        case accent
        /// A plain label: "tmux", a count.
        case neutral
        /// It worked: "Done", "Sent". The theme's green (palette 2).
        case success
        /// It didn't: "Failed". The theme's red, as `ErrorSeverity.error`.
        case failure
    }

    static let fillOpacity: CGFloat = 0.18

    let title: String
    var tone: Tone = .neutral
    var systemImage: String?

    @Environment(\.voicemuxAppTheme) private var theme

    init(_ title: String, tone: Tone = .neutral, systemImage: String? = nil) {
        self.title = title
        self.tone = tone
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage).imageScale(.small).accessibilityHidden(true)
            }
            Text(title)
        }
        .font(VoiceMuxFont.font(.caption, weight: .semibold))
        .textCase(nil)
        .foregroundStyle(Color(uiColor: Self.textUIColor(tone, theme: theme)))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color(uiColor: Self.fillUIColor(tone, theme: theme))))
    }

    /// The tone itself, legible at 3:1 (WCAG's bar for graphics) on every surface a badge sits on.
    static func toneUIColor(_ tone: Tone, theme: TerminalTheme?) -> UIColor {
        guard let theme else { return systemColor(tone) }
        if tone == .failure { return ErrorSeverity.error.uiColor(for: theme) }
        return ErrorSeverity.legible(
            toneHex(tone, theme: theme),
            on: ErrorSeverity.surfaces(of: theme),
            in: theme,
            at: ErrorSeverity.graphicContrast
        )
    }

    /// The capsule: the tone at 18%.
    static func fillUIColor(_ tone: Tone, theme: TerminalTheme?) -> UIColor {
        toneUIColor(tone, theme: theme).withAlphaComponent(fillOpacity)
    }

    /// The words: the tone, darkened or lightened until it reads at 4.5:1 on the capsule over every surface.
    static func textUIColor(_ tone: Tone, theme: TerminalTheme?) -> UIColor {
        // Without a theme the capsule's tint is the system's, and only the label colour is sure to read on it.
        guard let theme else { return .label }
        let fill = fillUIColor(tone, theme: theme)
        let capsules = ErrorSeverity.surfaces(of: theme).map { fill.composited(over: $0) }
        return ErrorSeverity.legible(
            toneHex(tone, theme: theme),
            on: capsules,
            in: theme,
            at: ErrorSeverity.textContrast
        )
    }

    private static func toneHex(_ tone: Tone, theme: TerminalTheme) -> UInt32 {
        switch tone {
        case .accent: theme.accentHex
        case .neutral:
            VoiceMuxAppPalette.sectionHeader.uiColor(for: theme)
                .composited(over: theme.terminalBackgroundUIColor).voicemuxHexValue
        case .success: theme.paletteHex(2)
        case .failure: theme.paletteHex(1)
        }
    }

    private static func systemColor(_ tone: Tone) -> UIColor {
        switch tone {
        case .accent: .tintColor
        case .neutral: .secondaryLabel
        case .success: .systemGreen
        case .failure: .systemRed
        }
    }
}

extension UIColor {
    /// This colour as `0xRRGGBB`, alpha dropped.
    var voicemuxHexValue: UInt32 {
        let (red, green, blue, _) = rgba
        func byte(_ channel: CGFloat) -> UInt32 { UInt32((min(1, max(0, channel)) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}
