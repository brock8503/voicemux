import SwiftUI

/// A Settings link row's label: an accent icon, the title, and an optional trailing value such as a count. At the
/// accessibility text sizes the icon sits above the title and the value below it, so the title takes the row's full
/// width. A one-word title such as Conversations can still be wider than the row there, so it stays on one line and
/// shrinks a little rather than breaking mid-word; a title of several words wraps between them.
struct VoiceMuxSettingsLinkLabel: View {
    let title: String
    let systemImage: String
    var value: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                // Label hides its icon from VoiceOver; a bare Image may be read out by its symbol name.
                icon.accessibilityHidden(true)
                titleText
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

    @ViewBuilder private var titleText: some View {
        if title.contains(where: \.isWhitespace) {
            Text(title)
        } else {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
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
