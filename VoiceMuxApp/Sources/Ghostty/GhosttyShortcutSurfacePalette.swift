import SwiftUI

enum GhosttyShortcutSurfacePalette {
    static let contentFill = Color(uiColor: .secondarySystemGroupedBackground)
    static let contentStroke = Color.primary.opacity(0.10)
    static let separator = Color(uiColor: .separator).opacity(0.55)

    static let embeddedFill = Color(uiColor: .secondarySystemFill)
    static let embeddedPressedFill = Color(uiColor: .tertiarySystemFill)
    @MainActor static var embeddedSelectedFill: Color { VoiceMuxAccent.selectedFill }

    static let cornerRadiusLarge: CGFloat = 22
    static let cornerRadiusMedium: CGFloat = 14
}

enum GhosttyShortcutTypography {
    static var sectionLabel: Font { VoiceMuxFont.font(.subheadline, weight: .semibold) }
    static var rowText: Font { VoiceMuxFont.font(.body) }
    static var collectionTitle: Font { VoiceMuxFont.font(.body, weight: .semibold) }
    static var secondaryText: Font { VoiceMuxFont.font(.footnote) }
    static var badge: Font { VoiceMuxFont.font(.caption, weight: .semibold) }

    static var compactControl: Font { VoiceMuxFont.font(.subheadline, weight: .semibold) }
    static let chromeIcon = Font.system(size: 15.5, weight: .semibold)

    static var shortcutCommandCompact: Font { VoiceMuxFont.font(.subheadline, weight: .semibold) }
    static var shortcutCommandFull: Font { VoiceMuxFont.font(.body, weight: .semibold) }
    static var shortcutHintCompact: Font { VoiceMuxFont.font(.caption2, weight: .medium) }

    static func addShortcutTileTitle(isEmpty: Bool) -> Font {
        isEmpty ? VoiceMuxFont.font(.subheadline, weight: .semibold) : VoiceMuxFont.font(.caption, weight: .semibold)
    }
}
