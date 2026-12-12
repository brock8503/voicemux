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
                SetupRowChevron()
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

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .accessibilityHidden(true)
                Text(title)
                if let badge {
                    Text(badge)
                        .font(VoiceMuxFont.font(.caption, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(VoiceMuxAccent.selectedFill, in: Capsule())
                }
                Spacer(minLength: 0)
                SetupRowChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(badge ?? "")
        .accessibilityIdentifier("settings.setup.\(focus.rawValue)")
    }
}

private struct SetupRowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(.footnote, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}
