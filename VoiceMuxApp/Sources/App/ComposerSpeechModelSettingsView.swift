import SwiftUI

/// Settings' "Speech model (experimental)": the recognisers dictation can use, the chosen one ticked.
struct ComposerSpeechModelSettingsView: View {
    @AppStorage(ComposerSpeechModel.defaultsKey) private var selection = ComposerSpeechModel.apple.rawValue
    @ObservedObject var downloads = ComposerSpeechModelDownloads.shared

    var body: some View {
        List {
            Section {
                ForEach(ComposerSpeechModel.allCases) { model in
                    row(model)
                }
            } footer: {
                Text(
                    "Applies from the next dictation. Everything runs on this iPhone. Until a downloaded model is "
                        + "ready, dictation uses Apple’s."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
            ForEach(ComposerSpeechModel.allCases.filter(\.needsDownload)) { model in
                ComposerSpeechModelDownloadSection(model: model, downloads: downloads)
            }
            #if DEBUG
            if ComposerSpeechModelProbe.isEnabled {
                Section { ComposerSpeechModelProbeRow() }
                    .homeListRowSurface()
            }
            #endif
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Speech Model")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ model: ComposerSpeechModel) -> some View {
        let isSelected = (ComposerSpeechModel(rawValue: selection) ?? .apple) == model
        return Button {
            selection = model.rawValue
            if model.needsDownload { downloads.download(model) }
            VoiceMuxLog.info(.settings, "speechModel.changed", ["model": model.rawValue])
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title)
                        .font(VoiceMuxFont.body)
                        .foregroundStyle(.primary)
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

/// A downloadable model's state under the list: its progress while it downloads, and Delete once it has files.
private struct ComposerSpeechModelDownloadSection: View {
    let model: ComposerSpeechModel
    @ObservedObject var downloads: ComposerSpeechModelDownloads

    var body: some View {
        let status = downloads.status(of: model)
        if status != .absent {
            Section {
                switch status {
                case .downloading(let fraction):
                    ProgressView(value: fraction) {
                        Text("Downloading \(model.title)").font(VoiceMuxFont.body)
                    } currentValueLabel: {
                        Text(fraction, format: .percent.precision(.fractionLength(0))).voicemuxToggleSubtitle()
                    }
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("settings.speechModel.\(model.rawValue).progress")
                case .failed:
                    Button("Download Again") { downloads.download(model) }
                        .tint(VoiceMuxAccent.fill)
                        .accessibilityIdentifier("settings.speechModel.\(model.rawValue).retry")
                case .ready, .absent:
                    EmptyView()
                }
                ConfirmedDestructiveButton(
                    title: status.isDownloading ? "Stop and Delete" : "Delete Download",
                    question: "Delete \(model.title)? Dictation goes back to Apple’s until you download it again.",
                    confirm: "Delete",
                    identifier: "settings.speechModel.\(model.rawValue).delete"
                ) {
                    downloads.delete(model)
                }
            } header: {
                VoiceMuxSectionHeader(model.title)
            } footer: {
                Text(status == .failed ? "The download didn’t finish. Check the connection and try again." : "")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
    }
}
