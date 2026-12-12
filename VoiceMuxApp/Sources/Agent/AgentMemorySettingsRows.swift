import SwiftUI

/// Settings' memory rows in the Agent section: "Remember conversations" and "Clear Conversation History". Shown in
/// every build.
struct AgentMemorySettingsRows: View {
    static let rememberTitle = "Remember conversations"
    static let rememberHelp =
        "The agent remembers the last 7 days of conversations on this iPhone and can search them. Off, it neither "
        + "keeps nor uses them, and nothing is deleted."
    static let clearTitle = "Clear Conversation History"
    static let clearMessage = "This deletes every remembered conversation and its summary from this iPhone."

    var store: AgentHistoryStore = .shared

    @AppStorage(AgentHistoryKeeper.isEnabledKey) private var remembers = true
    @State private var isConfirmingClear = false
    @State private var didClear = false

    var body: some View {
        Toggle(isOn: $remembers) {
            Text(Self.rememberTitle)
            Text(Self.rememberHelp).voicemuxToggleSubtitle()
        }
        .font(VoiceMuxFont.body)
        .tint(VoiceMuxAccent.fill)
        .accessibilityIdentifier("agent.settings.remember")

        Button(Self.clearTitle, role: .destructive) { isConfirmingClear = true }
            .font(VoiceMuxFont.body)
            .disabled(didClear)
            .accessibilityIdentifier("agent.settings.clear-history")
            .confirmationDialog(Self.clearTitle + "?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    clear()
                    didClear = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.clearMessage)
            }
    }

    /// Deletes the turns and the summary. A compaction running then sees the clear and doesn't save.
    func clear() {
        store.clear()
        VoiceMuxLog.info(.agent, "history.cleared")
    }
}
