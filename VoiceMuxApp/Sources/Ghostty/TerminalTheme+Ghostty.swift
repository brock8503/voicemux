import SwiftUI
import UIKit

extension TerminalTheme {
    /// Ghostty's built-in 16-colour palette: Tomorrow Night, with brights from Tomorrow Night Bright. It matches
    /// `Name.default` in the GhosttyKit fork's `color.zig`. Used for `.ghosttyDefault`, which emits no `palette`
    /// config lines.
    private static let ghosttyDefaultPalette: [UInt32] = [
        0x1D1F21, 0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7, 0xC5C8C6,
        0x666666, 0xD54E53, 0xB9CA4A, 0xE7C547, 0x7AA6DA, 0xC397D8, 0x70C0B1, 0xEAEAEA,
    ]

    /// RGB for ANSI palette entry `index` (0...15). Parses `palette = N=#hex` from `ghosttyConfigLines`,
    /// falling back to Ghostty's default palette. Out-of-range indexes return the foreground color.
    func paletteHex(_ index: Int) -> UInt32 {
        guard (0...15).contains(index) else { return terminalForegroundHex }
        for line in ghosttyConfigLines {
            let parts = line.split(separator: "=", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3, parts[0] == "palette", Int(parts[1]) == index,
                  parts[2].hasPrefix("#"), let value = UInt32(parts[2].dropFirst(), radix: 16)
            else { continue }
            return value
        }
        return Self.ghosttyDefaultPalette[index]
    }

    func paletteUIColor(_ index: Int) -> UIColor {
        UIColor(voicemuxHex: paletteHex(index))
    }

    func paletteColor(_ index: Int) -> Color {
        Color(uiColor: paletteUIColor(index))
    }

    /// The preview drawer's raised surface.
    var drawerSurface: Color {
        Color(uiColor: terminalUIColor(hex: drawerSurfaceHex))
    }

    /// The drawer's edge hairline.
    var drawerHairline: Color {
        Color(uiColor: terminalUIColor(hex: drawerHairlineHex))
    }

    var terminalSurfaceBackground: Color {
        Color(uiColor: terminalBackgroundUIColor)
    }

    var terminalChromeColorScheme: ColorScheme {
        isLight ? .light : .dark
    }

    var terminalKeyboardAppearance: UIKeyboardAppearance {
        switch terminalChromeColorScheme {
        case .light:
            .light
        case .dark:
            .dark
        @unknown default:
            .default
        }
    }
}
