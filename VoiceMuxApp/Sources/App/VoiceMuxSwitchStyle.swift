import SwiftUI

/// Every switch in the app: the system's own, except at the accessibility text sizes, where the title takes the
/// row's whole width and the switch sits under it. Beside the switch, a long word ("conversations") at those sizes
/// is wider than what is left of the row, and breaks mid-word. `voicemuxAppTheme` sets it for the app's views.
struct VoiceMuxSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        VoiceMuxSwitchBody(configuration: configuration)
    }
}

private struct VoiceMuxSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                // Read once, by the switch: its hidden label is still what VoiceOver reads.
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        } else {
            Toggle(configuration).toggleStyle(.switch)
        }
    }
}
