import SwiftUI

/// Settings' "Speech model (experimental)": the recognisers dictation can use, the chosen one ticked.
struct ComposerSpeechModelSettingsView: View {
    @AppStorage(ComposerSpeechModel.defaultsKey) private var selection = ComposerSpeechModel.apple.rawValue

    var body: some View {
        List {
            Section {
                ForEach(ComposerSpeechModel.allCases) { model in
                    row(model)
                }
            } footer: {
                Text("Applies from the next dictation. Everything runs on this iPhone.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .navigationTitle("Speech Model")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ model: ComposerSpeechModel) -> some View {
        let isSelected = (ComposerSpeechModel(rawValue: selection) ?? .apple) == model
        return Button {
            selection = model.rawValue
            VoiceMuxLog.info(.settings, "speechModel.changed", ["model": model.rawValue])
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title)
                        .font(VoiceMuxFont.body)
                        .foregroundStyle(Color(uiColor: .label))
                    Text(model.detail).voicemuxToggleSubtitle()
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(VoiceMuxFont.body.weight(.semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings.speechModel.\(model.rawValue)")
    }
}

/// The Settings row's label: its title and the model chosen now. "Experimental" sits in the subtitle: as part of
/// the title, "(experimental)" is wider than the row at the largest text size and breaks inside the word.
struct ComposerSpeechModelRowLabel: View {
    @AppStorage(ComposerSpeechModel.defaultsKey) private var selection = ComposerSpeechModel.apple.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Speech Model")
            Text("Experimental. Now: \((ComposerSpeechModel(rawValue: selection) ?? .apple).title)")
                .voicemuxToggleSubtitle()
        }
    }
}
