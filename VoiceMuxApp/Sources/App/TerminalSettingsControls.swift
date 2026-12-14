import SwiftUI

// Settings' terminal controls, shared with the setup wizard's pages so both draw the same rows. Each takes its
// value and how to change it; the caller decides how a change is saved.

/// The terminal theme: segmented where the four names fit, else the app's menu, where segment labels would clip.
struct TerminalThemePicker: View {
    @Binding var selection: TerminalTheme

    var body: some View {
        VoiceMuxSegmentedPicker(title: "Terminal theme", selection: $selection, valueTitle: selection.pickerTitle) {
            options
        }
        .accessibilityIdentifier("settings.theme")
    }

    private var options: some View {
        ForEach(TerminalTheme.allCases) { theme in
            Text(theme.pickerTitle).tag(theme)
        }
    }
}

/// "Use default size" and the Font size stepper under it, with the size's source line.
struct TerminalFontSizeRows<SourceLine: View>: View {
    let fontSize: Float32?
    @Binding var useDefault: Bool
    @Binding var explicitSize: Double
    let sourceLine: SourceLine

    var body: some View {
        Toggle("Use default size", isOn: $useDefault)
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("settings.use-default-font")

        Stepper(
            value: $explicitSize,
            in: Double(TerminalSettings.minimumFontSize)...Double(TerminalSettings.maximumFontSize),
            step: 1
        ) {
            LabeledContent("Font size") {
                Text(Int(fontSize ?? TerminalSettings.defaultExplicitFontSize), format: .number)
                    .font(VoiceMuxFont.body).monospacedDigit()
                    .foregroundStyle(fontSize == nil ? .secondary : .primary)
            }
            .accessibilityIdentifier("settings.font-size")
        }
        .disabled(fontSize == nil)
        .accessibilityIdentifier("settings.font-size.stepper")
        .settingSourceLine(sourceLine)
    }
}

/// "Pinch to resize text", saying what a pinch does either way.
struct TerminalPinchToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Pinch to resize text")
            Text(isOn
                 ? "Pinching the terminal changes its text size. Zoom panes from the menu."
                 : "Pinching the terminal zooms in and out of panes.")
                .voicemuxToggleSubtitle()
        }
        .tint(VoiceMuxAccent.fill)
        .accessibilityIdentifier("settings.pinch-resizes-text")
    }
}

/// The Width section: the terminal's width as a percent of the screen's, from the screen's own to twice it.
struct TerminalWidthSection: View {
    @Binding var percent: Int
    /// The shown session's columns at the screen's own width, for the value's column count; nil without one.
    let screenColumns: Int?

    private static let sliderRange = Double(TerminalSettings.terminalWidthPercentRange.lowerBound)
        ... Double(TerminalSettings.terminalWidthPercentRange.upperBound)

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Terminal width")
                    Spacer()
                    Text(TerminalSettings.terminalWidthLabel(percent: percent, screenColumns: screenColumns))
                        .monospacedDigit()
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("settings.terminal-width.value")
                }
                Slider(
                    value: Binding(
                        get: { Double(percent) },
                        set: { percent = Int($0.rounded()) }
                    ),
                    in: Self.sliderRange,
                    step: Double(TerminalSettings.terminalWidthPercentStep)
                )
                .tint(VoiceMuxAccent.fill)
                // The title above is a separate text, so VoiceOver would read the slider unnamed.
                .accessibilityLabel("Terminal width")
                .accessibilityValue("\(percent)%")
                .accessibilityIdentifier("settings.terminal-width")
                HStack {
                    Text("Screen")
                    Spacer()
                    Text("2\u{00D7} screen")
                }
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityHidden(true)
            }
        } header: {
            VoiceMuxSectionHeader("Width")
        } footer: {
            Text(
                "Wider than the screen, the terminal scrolls left and right, and swiping no longer switches "
                    + "windows; use the title menu to change windows. tmux sees the wider size, so programs lay "
                    + "out for it."
            )
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }
}

/// The Scrolling section's "Tall terminal".
struct TerminalTallTerminalSection: View {
    @Binding var isOn: Bool

    var body: some View {
        Section {
            Toggle("Tall terminal", isOn: $isOn)
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.tall-terminal")
        } header: {
            VoiceMuxSectionHeader("Scrolling")
        } footer: {
            Text("Keeps more rows above the screen, for smoother scrolling.")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }
}

/// The Screen section's "Keep screen on".
struct TerminalKeepScreenOnSection: View {
    @Binding var isOn: Bool

    var body: some View {
        Section {
            Toggle("Keep screen on", isOn: $isOn)
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("settings.keep-screen-on")
        } header: {
            VoiceMuxSectionHeader("Screen")
        } footer: {
            Text("While VoiceMux is open, the screen doesn't dim or lock. This uses more battery.")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }
}

/// "Shell History": how many of the shell's recent commands the hist key lists.
struct ShellHistoryLimitStepper: View {
    @Binding var limit: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Everything stacked, as the link rows have it: the icon, the title and the count, then the stepper
            // on its own line, so the count keeps the row's whole width and does not wrap beside the stepper.
            VStack(alignment: .leading, spacing: 8) {
                icon.accessibilityHidden(true)
                titles
                stepper { Text("Shell History") }
                    .labelsHidden()
                    .accessibilityValue("Last \(limit) commands")
            }
        } else {
            stepper { Label { titles } icon: { icon } }
        }
    }

    private func stepper(@ViewBuilder label: () -> some View) -> some View {
        Stepper(
            value: $limit,
            in: TerminalSettings.shellHistoryLimits,
            step: TerminalSettings.shellHistoryLimitStep,
            label: label
        )
        .accessibilityIdentifier("settings.shellHistoryLimit")
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Shell History")
            Text("Last \(limit) commands")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .monospacedDigit()
        }
    }

    private var icon: some View {
        Image(systemName: "terminal")
            .foregroundStyle(VoiceMuxAccent.fill)
    }
}

/// This iPhone's toolbar keys: a row per key (pick another, swipe to delete, drag to reorder), Add Key, and Reset
/// to Defaults once they differ from the default.
struct TerminalToolbarKeysSections: View {
    @Binding var settings: TerminalSettings
    let header: String
    var footer = "The toolbar shows as many keys as fit; swipe it for the rest. Touch and hold the first key on show "
        + "to open Shortcuts."

    var body: some View {
        Section {
            ForEach(settings.toolbarKeys.values.indices, id: \.self) { index in
                keyPicker(index: index)
                    .deleteDisabled(settings.toolbarKeys.count == 1)
            }
            .onDelete { settings.toolbarKeys.remove(atOffsets: $0) }
            .onMove { settings.toolbarKeys.move(fromOffsets: $0, toOffset: $1) }

            NavigationLink {
                TerminalToolbarKeyAddView { settings.toolbarKeys.append($0) }
            } label: {
                Label {
                    Text("Add Key")
                } icon: {
                    Image(systemName: "plus")
                        .foregroundStyle(VoiceMuxAccent.fill)
                }
            }
            .accessibilityIdentifier("settings.toolbar-keys.add")
        } header: {
            VoiceMuxSectionHeader(header)
        } footer: {
            Text(footer)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()

        if settings.toolbarKeys != .default {
            Section {
                Button {
                    settings.toolbarKeys = .default
                } label: { ResetToDefaultsLabel() }
                .accessibilityIdentifier("settings.toolbar-keys.reset")
            }
            .homeListRowSurface()
        }
    }

    private func keyPicker(index: Int) -> some View {
        Picker("Key \(index + 1)", selection: binding(index: index)) {
            Section(voiceMuxHeader: "Modifiers") {
                ForEach(TerminalToolbarKey.modifierKeys, id: \.self) { key in
                    Text(key.settingsTitle).tag(key)
                }
            }
            Section(voiceMuxHeader: "Keys") {
                ForEach(TerminalToolbarKey.sendingKeys, id: \.self) { key in
                    Text(key.settingsTitle).tag(key)
                }
            }
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("settings.toolbar-keys.slot.\(index)")
    }

    private func binding(index: Int) -> Binding<TerminalToolbarKey> {
        Binding(
            get: { settings.toolbarKeys.values.indices.contains(index) ? settings.toolbarKeys[index] : .escape },
            set: { value in
                guard settings.toolbarKeys.values.indices.contains(index) else { return }
                settings.toolbarKeys[index] = value
            }
        )
    }
}

/// The composer row's own items, and Reset to Defaults once it has any.
struct TerminalComposerRowSections: View {
    @Binding var settings: TerminalSettings
    @ObservedObject var shortcutStore: ShortcutStore
    let header: String
    var footer = "Shown in the composer's button row under the text field, after +. It starts empty."

    var body: some View {
        DeviceInputItemsSection(
            items: $settings.composerBase,
            shortcutStore: shortcutStore,
            header: header,
            footer: footer,
            identifier: "settings.inputs.composer.base"
        )

        if !settings.composerBase.isEmpty {
            Section {
                Button {
                    settings.composerBase = []
                } label: { ResetToDefaultsLabel() }
                .accessibilityIdentifier("settings.inputs.composer.base.reset")
            }
            .homeListRowSurface()
        }
    }
}
