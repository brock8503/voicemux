import SwiftUI

/// What is wrong with the server's `@voicemux-*` tmux options: each refused option with its code and why, and
/// whether the config is in a format newer than this app reads.
struct TmuxConfigProblemsView: View {
    static let newerSchemaMessage = "Your tmux config uses a newer VoiceMux config format. Update the app."

    let problems: [TmuxConfigProblem]
    let isNewerSchema: Bool

    var body: some View {
        Form {
            if isNewerSchema {
                Section {
                    Text(Self.newerSchemaMessage)
                        .foregroundStyle(ErrorSeverity.warning.text)
                        .accessibilityIdentifier("tmuxProblems.newer-schema")
                }
                .homeListRowSurface()
            }

            Section {
                if problems.isEmpty {
                    Text("No problems with this server's tmux config.")
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(problem.option)
                                .font(VoiceMuxFont.font(.body, weight: .semibold))
                            Spacer(minLength: 8)
                            Text(problem.code.rawValue)
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                        Text(problem.message)
                            .font(VoiceMuxFont.footnote)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("tmuxProblems.problem")
                }
            } footer: {
                if !problems.isEmpty {
                    Text("VoiceMux skips these options and uses this iPhone's settings or the defaults instead.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("tmux config")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("tmuxProblems.list")
    }
}
