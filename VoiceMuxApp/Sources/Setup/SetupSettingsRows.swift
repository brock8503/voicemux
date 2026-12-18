import SwiftUI

/// The top of Settings: the full wizard again, from step 1.
struct SetupRunAgainRow: View {
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run setup again")
                        .font(VoiceMuxFont.headline)
                    Text("Server, voice, look, plugin")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                Spacer(minLength: 0)
                RowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("settings.setup.run-again")
    }
}

/// The top of a Settings group: its focused wizard, with the step's badge ("not set up", "installed").
struct SetupGroupRow: View {
    let focus: SetupFocus
    let step: any SetupStep
    let onOpen: () -> Void

    /// Read as the row draws, so it follows the step's state.
    var title: String { step.settingsRowTitle }
    var badge: String? { step.settingsBadge }

    init(focus: SetupFocus, step: any SetupStep, onOpen: @escaping () -> Void) {
        self.focus = focus
        self.step = step
        self.onOpen = onOpen
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                // The sparkle stays beside the title, as Run setup again's does. At the accessibility sizes the badge
                // goes under the title on a line of its own, as a link row's value does, so neither breaks a word a
                // line beside the other.
                icon
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                        if let badge { VoiceMuxBadge(badge, tone: .accent).fixedSize() }
                    }
                } else {
                    Text(title)
                    if let badge { VoiceMuxBadge(badge, tone: .accent) }
                }
                Spacer(minLength: 0)
                RowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(badge ?? "")
        .accessibilityIdentifier("settings.setup.\(focus.rawValue)")
    }

    private var icon: some View {
        Image(systemName: "sparkles")
            .foregroundStyle(VoiceMuxAccent.fill)
            .accessibilityHidden(true)
    }
}
