import SwiftUI

/// Settings' memory rows in the Agent section: "Remember conversations", "Clear Agent Memory" (the agent's
/// memory between calls) and Conversations, the user's own chat history. Shown in every build.
struct AgentMemorySettingsRows: View {
    static let rememberTitle = "Remember conversations"
    static let rememberHelp =
        "The agent remembers the last 7 days of conversations on this iPhone and can search them. Off, it neither "
        + "keeps nor uses them, and nothing is deleted. Conversations you can read back are under Conversations."
    static let clearTitle = "Clear Agent Memory"
    static let clearConfirm = "Clear Memory"
    static let clearMessage = "This deletes the agent's memory of recent conversations from this iPhone. Your chat "
        + "history in Conversations isn't changed."

    var store: AgentHistoryStore = .shared
    @ObservedObject var chatLog: AgentChatLog = .shared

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
                Button(Self.clearConfirm, role: .destructive) {
                    clear()
                    didClear = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(Self.clearMessage)
            }

        NavigationLink {
            AgentChatLogView(log: chatLog)
        } label: {
            Label {
                Text("Conversations")
            } icon: {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .foregroundStyle(VoiceMuxAccent.fill)
            }
        }
        .font(VoiceMuxFont.body)
        .badge(chatLog.entries.count)
        .accessibilityIdentifier("agent.settings.conversations")
        .onAppear { chatLog.reload() }
    }

    /// Deletes the turns and the summary. A compaction running then sees the clear and doesn't save.
    func clear() {
        store.clear()
        VoiceMuxLog.info(.agent, "history.cleared")
    }
}
