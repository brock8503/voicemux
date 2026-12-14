import SwiftUI

/// A Settings link row's label: an accent icon, the title, and an optional trailing value such as a count. At the
/// accessibility text sizes the icon sits above the title and the value below it, so the title takes the row's full
/// width and a word such as Shortcuts or Conversations wraps whole instead of breaking beside the icon.
struct VoiceMuxSettingsLinkLabel: View {
    let title: String
    let systemImage: String
    var value: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                // Label hides its icon from VoiceOver; a bare Image would be read out by its symbol name.
                icon.accessibilityHidden(true)
                Text(title)
                if let value { valueText(value) }
            }
        } else {
            Label {
                if let value {
                    LabeledContent(title) { valueText(value) }
                } else {
                    Text(title)
                }
            } icon: {
                icon
            }
        }
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .foregroundStyle(VoiceMuxAccent.fill)
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
    }
}
