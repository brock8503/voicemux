import SwiftUI

/// A saved conversation, read back: what was said in the drawer's bubbles and each tool step as a chip, from the
/// top. Opened from Settings > Agent > Conversations.
struct AgentChatLogTranscriptView: View {
    static let unreadableText = "This conversation couldn't be read."

    let entry: AgentChatLogEntry
    let store: AgentChatLogStore

    @State private var conversation: AgentChatLogConversation?
    @State private var didLoad = false
    @State private var width: CGFloat = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                Text(entry.place)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agent.chatlog.place")
                if let conversation {
                    ForEach(conversation.turns.turns, id: \.id) { turn in
                        row(turn)
                    }
                } else if didLoad {
                    Text(Self.unreadableText)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("agent.chatlog.unreadable")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width - 24 } action: { width = $0 }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(entry.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !didLoad else { return }
            conversation = store.conversation(entry.id)
            didLoad = true
        }
    }

    @ViewBuilder private func row(_ turn: AgentHistoryTurn) -> some View {
        switch turn.kind {
        case .user, .agent:
            AgentBubbleView(
                id: turn.id, text: turn.text, isUser: turn.kind == .user,
                maxWidth: max(width, 0) * AgentBubbleView.widthFraction
            )
        case .tool:
            AgentChatLogToolChip(turn: turn)
        }
    }
}

/// A tool step in a saved conversation: what it did, the first pane, window, session or server it named, and, when
/// it failed or was denied, that word, in its label for VoiceOver as well.
struct AgentChatLogToolChip: View {
    let turn: AgentHistoryTurn

    private var title: String {
        ([AgentActionPhrase.title(tool: turn.text, action: nil)] + turn.targets.prefix(1)).joined(separator: " · ")
    }

    /// "Failed" or "Denied"; nil for a step that ran.
    private var problem: String? {
        switch turn.outcome {
        case "failed": "Failed"
        case "denied": "Denied"
        default: nil
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: problem == nil ? "wrench.and.screwdriver" : "exclamationmark.triangle.fill")
                .foregroundStyle(problem == nil ? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader)
                    : AnyShapeStyle(ErrorSeverity.error.text))
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(.primary)
            if let problem {
                Text(problem)
                    .foregroundStyle(ErrorSeverity.error.text)
            }
        }
        .font(VoiceMuxFont.font(.footnote))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(VoiceMuxAppPalette.rowSurface))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([title, problem].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityIdentifier("agent.chatlog.tool.\(turn.id)")
    }
}
