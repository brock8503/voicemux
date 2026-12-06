import SwiftUI
import UIKit

/// Settings' Set Up Instant History: for each shell, the one line that turns on instant history (the plugin's prompt
/// hook), the startup file it goes in, and Copy. With the hook, a pane's hist menu lists a command as soon as it
/// ends; without it, the menu reads the history file when it opens.
struct ShellHistorySetUpView: View {
    @State private var copied: ShellHistoryShell?

    static let title = "Set Up Instant History"
    static let footnote = "Add the line for your shell to its startup file on the server, then open a new shell. "
        + "The hist menu then lists each command as soon as it ends."

    var body: some View {
        Form {
            ForEach(ShellHistoryShell.allCases, id: \.self) { shell in
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(shell.hookLine)
                            .font(VoiceMuxFont.footnote)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("settings.shell-history.setup.\(shell.rawValue).line")
                        Text("Add to \(shell.startupFile)")
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    Button {
                        UIPasteboard.general.string = shell.hookLine
                        copied = shell
                    } label: {
                        Label(copied == shell ? "Copied" : "Copy", systemImage: copied == shell ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityIdentifier("settings.shell-history.setup.\(shell.rawValue).copy")
                } header: {
                    Text(shell.rawValue)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                } footer: {
                    if shell == ShellHistoryShell.allCases.last {
                        Text(Self.footnote)
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
                .homeListRowSurface()
            }
        }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
