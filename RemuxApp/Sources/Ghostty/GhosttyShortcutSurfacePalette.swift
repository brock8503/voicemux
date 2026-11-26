import SwiftUI

enum GhosttyShortcutSurfacePalette {
    static let contentFill = Color(uiColor: .secondarySystemGroupedBackground)
    static let contentStroke = Color.primary.opacity(0.10)
    static let separator = Color(uiColor: .separator).opacity(0.55)

    static let embeddedFill = Color(uiColor: .secondarySystemFill)
    static let embeddedPressedFill = Color(uiColor: .tertiarySystemFill)
    @MainActor static var embeddedSelectedFill: Color { RemuxAccent.selectedFill }

    static let cornerRadiusLarge: CGFloat = 22
    static let cornerRadiusMedium: CGFloat = 14
}

enum GhosttyShortcutTypography {
    static var sectionLabel: Font { RemuxFont.font(.subheadline, weight: .semibold) }
    static var rowText: Font { RemuxFont.font(.body) }
    static var collectionTitle: Font { RemuxFont.font(.body, weight: .semibold) }
    static var secondaryText: Font { RemuxFont.font(.footnote) }
    static var badge: Font { RemuxFont.font(.caption, weight: .semibold) }

    static var compactControl: Font { RemuxFont.font(.subheadline, weight: .semibold) }
    static let chromeIcon = Font.system(size: 15.5, weight: .semibold)

    static var shortcutCommandCompact: Font { RemuxFont.font(.subheadline, weight: .semibold) }
    static var shortcutCommandFull: Font { RemuxFont.font(.body, weight: .semibold) }
    static var shortcutHintCompact: Font { RemuxFont.font(.caption2, weight: .medium) }

    static func addShortcutTileTitle(isEmpty: Bool) -> Font {
        isEmpty ? RemuxFont.font(.subheadline, weight: .semibold) : RemuxFont.font(.caption, weight: .semibold)
    }
}
