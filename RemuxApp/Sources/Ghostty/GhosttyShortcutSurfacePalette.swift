import SwiftUI

enum GhosttyShortcutSurfacePalette {
    static let contentFill = Color(uiColor: .secondarySystemGroupedBackground)
    static let contentStroke = Color.primary.opacity(0.10)
    static let separator = Color(uiColor: .separator).opacity(0.55)

    static let embeddedFill = Color(uiColor: .secondarySystemFill)
    static let embeddedPressedFill = Color(uiColor: .tertiarySystemFill)
    static let embeddedSelectedFill = RemuxAccent.selectedFill

    static let cornerRadiusLarge: CGFloat = 22
    static let cornerRadiusMedium: CGFloat = 14
}

enum GhosttyShortcutTypography {
    static let sectionLabel = RemuxFont.font(.subheadline, weight: .semibold)
    static let rowText = RemuxFont.font(.body)
    static let collectionTitle = RemuxFont.font(.body, weight: .semibold)
    static let secondaryText = RemuxFont.font(.footnote)
    static let badge = RemuxFont.font(.caption, weight: .semibold)

    static let compactControl = RemuxFont.font(.subheadline, weight: .semibold)
    static let chromeIcon = Font.system(size: 15.5, weight: .semibold)

    static let shortcutCommandCompact = RemuxFont.font(.subheadline, weight: .semibold)
    static let shortcutCommandFull = RemuxFont.font(.body, weight: .semibold)
    static let shortcutHintCompact = RemuxFont.font(.caption2, weight: .medium)

    static func addShortcutTileTitle(isEmpty: Bool) -> Font {
        isEmpty ? RemuxFont.font(.subheadline, weight: .semibold) : RemuxFont.font(.caption, weight: .semibold)
    }
}
