import SwiftUI

/// What a Settings row says about where its value comes from: the server's tmux config, this iPhone or the
/// built-in default, and the tmux value beside it when that isn't the one in use.
struct TerminalSettingSourceLabel {
    /// `tmuxValueIsMissing` is a tmux font this iPhone doesn't have.
    static func text(
        source: TerminalSettingSource,
        tmuxValue: String?,
        tmuxValueIsMissing: Bool = false
    ) -> (primary: String, secondary: String?) {
        switch source {
        case .tmux:
            ("tmux", nil)
        case .thisDevice:
            ("This iPhone", tmuxValue.map { tmuxValueIsMissing ? "tmux: \($0) isn't on this iPhone" : "tmux: \($0)" })
        case .builtIn:
            // A built-in value with a tmux value beside it is a tmux font this iPhone doesn't have.
            ("Default", tmuxValue.map { "tmux: \($0) isn't on this iPhone" })
        }
    }

    /// Whether the row offers `Use tmux value`: this iPhone overrides a tmux value it could use.
    static func offersTmuxValue(source: TerminalSettingSource, tmuxValue: String?, tmuxValueIsMissing: Bool) -> Bool {
        source == .thisDevice && tmuxValue != nil && !tmuxValueIsMissing
    }
}

/// The line under a setting's control saying where its value comes from, with `Use tmux value` when this iPhone
/// overrides a value the server's tmux config sets.
struct TerminalSettingSourceLine: View {
    let key: TerminalSettingKey
    /// The setting's name, for VoiceOver.
    let title: String
    let source: TerminalSettingSource
    let tmuxValue: String?
    let tmuxValueIsMissing: Bool
    let onUseTmuxValue: () -> Void

    var body: some View {
        let label = TerminalSettingSourceLabel.text(
            source: source,
            tmuxValue: tmuxValue,
            tmuxValueIsMissing: tmuxValueIsMissing
        )
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label.primary)
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(source == .tmux ? VoiceMuxAccent.fill : .secondary)
                if let secondary = label.secondary {
                    Text(secondary)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title) source")
            .accessibilityValue([label.primary, label.secondary].compactMap(\.self).joined(separator: ", "))
            .accessibilityIdentifier("settings.source.\(key.rawValue)")

            Spacer(minLength: 0)

            if TerminalSettingSourceLabel.offersTmuxValue(
                source: source,
                tmuxValue: tmuxValue,
                tmuxValueIsMissing: tmuxValueIsMissing
            ) {
                Button("Use tmux value", action: onUseTmuxValue)
                    .font(VoiceMuxFont.footnote)
                    .tint(VoiceMuxAccent.fill)
                    // Only the button acts, not the whole row.
                    .buttonStyle(.borderless)
                    .accessibilityHint("\(title) follows this server's tmux config again.")
                    .accessibilityIdentifier("settings.useTmux.\(key.rawValue)")
            }
        }
    }
}
