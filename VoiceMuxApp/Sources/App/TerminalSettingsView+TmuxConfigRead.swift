import SwiftUI

extension TerminalSettingsView {
    /// Under the tmux section's header: the server's tmux config couldn't be read and an older copy is in use,
    /// in the warning colour like the newer-format line, with Try Again while a session can read it.
    func tmuxConfigReadWarning(_ warning: String, serverID: SavedServer.ID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(warning)
            } icon: {
                Image(systemName: ErrorSeverity.warning.systemImage)
                    .accessibilityHidden(true)
            }
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(ErrorSeverity.warning.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Warning: \(warning)")
            .accessibilityIdentifier("settings.tmux.read-failed")
            if model.canReadTmuxConfigAgain(serverID: serverID) {
                Button(ErrorCopy.tryAgain) { model.readTmuxConfigAgain(serverID: serverID) }
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("settings.tmux.read-failed.retry")
            }
        }
    }

    /// The tmux config row's count of problems, shown and spoken. While a read fails it counts the earlier copy's,
    /// and says so, so "No problems" under the warning doesn't read as the server's config being fine; with no
    /// copy at all there is nothing to count.
    static func tmuxProblemsSummary(
        _ count: Int, of copy: TmuxConfigReadState.Copy
    ) -> (shown: String, spoken: String) {
        let shown = count == 0 ? "No problems" : "\(count)"
        let spoken = count == 0 ? "No problems" : "\(count) problem\(count == 1 ? "" : "s")"
        switch copy {
        case .current: return (shown, spoken)
        case .earlier: return ("\(shown) (earlier copy)", "\(spoken) in the earlier copy")
        case .none: return ("Not read", "Not read yet")
        }
    }
}
