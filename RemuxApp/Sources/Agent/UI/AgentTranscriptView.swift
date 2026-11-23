import SwiftUI

/// The whole conversation: bubbles for what was said and a card for every tool call, in order.
///
/// The transcript follows its end until the reader drags it, and follows again once they scroll back to the
/// bottom or tap the "New messages" pill a new item brings up meanwhile. Whatever grows or changes while it
/// follows (a streaming reply, a tool's status) stays in view without animating; something the user sent
/// always brings it back to the end (`AgentAutoScrollPolicy`).
///
/// A call waiting for approval is drawn by `approvalCard` when it returns a view, and as a plain tool card
/// otherwise.
struct AgentTranscriptView: View {
    @ObservedObject var session: AgentSession
    let approvalCard: (AgentToolRecord) -> AnyView?

    /// Whether new and growing content is kept in view; only a drag by the reader clears it.
    @State private var isFollowing = true
    @State private var isNearBottom = true
    @State private var isDragging = false
    @State private var hasUnseenItems = false
    /// The transcript's length and last item as last seen, to tell a new item from other changes.
    @State private var seenCount = 0
    @State private var seenLastID: String?
    @State private var width: CGFloat = 0
    /// The pill's arrow, growing with its label.
    @ScaledMetric(relativeTo: .caption) private var pillArrowSize: CGFloat = 10

    private static let bottomID = "agent.transcript.bottom"

    init(session: AgentSession, approvalCard: @escaping (AgentToolRecord) -> AnyView? = { _ in nil }) {
        self.session = session
        self.approvalCard = approvalCard
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if session.transcript.isEmpty {
                        Text("Nothing said yet.")
                            .font(RemuxFont.font(.footnote))
                            .foregroundStyle(RemuxAppPalette.sectionHeader)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 24)
                    }
                    ForEach(session.transcript) { item in
                        row(item)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            // On the scroll view alone, so the pill over it keeps its own identifier.
            .accessibilityIdentifier("agent.transcript")
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .onScrollGeometryChange(for: Bool.self, of: Self.isNearBottom) { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom, !isDragging { resumeFollowing() }
            }
            .onScrollPhaseChange { _, phase in
                isDragging = phase == .interacting
                if isDragging {
                    isFollowing = false
                } else if phase == .idle, isNearBottom {
                    resumeFollowing()
                }
            }
            // Any growth or change while following, from a new item to a streaming reply to a tool's status.
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { _, _ in
                if isFollowing { scrollToBottom(proxy, animated: false) }
            }
            .onAppear {
                seenCount = session.transcript.count
                seenLastID = session.transcript.last?.id
            }
            .onChange(of: session.transcript.count) { _, _ in
                transcriptChanged(proxy: proxy)
            }
            .onChange(of: session.transcript.last?.id) { _, _ in
                transcriptChanged(proxy: proxy)
            }
            .overlay(alignment: .bottom) {
                if hasUnseenItems {
                    newMessagesPill {
                        resumeFollowing()
                        scrollToBottom(proxy, animated: true)
                    }
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: AgentTranscriptItem) -> some View {
        let bubbleWidth = max(width - 24, 0) * AgentBubbleView.widthFraction
        switch item {
        case .user(let id, let text):
            AgentBubbleView(id: id, text: text, isUser: true, maxWidth: bubbleWidth)
        case .agent(let id, let text, _):
            if !text.isEmpty {
                AgentBubbleView(id: id, text: text, isUser: false, maxWidth: bubbleWidth)
            }
        case .tool(let record):
            if record.status == .awaitingApproval, let card = approvalCard(record) {
                card
            } else {
                AgentToolCardView(record: record)
            }
        }
    }

    private static func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        let visibleBottom = geometry.contentOffset.y + geometry.containerSize.height
        let contentBottom = geometry.contentSize.height + geometry.contentInsets.bottom
        return contentBottom - visibleBottom <= AgentAutoScrollPolicy.nearBottomThreshold
    }

    /// A new last item: follows when the policy says to, otherwise flags it as unseen.
    private func transcriptChanged(proxy: ScrollViewProxy) {
        let transcript = session.transcript
        let last = transcript.last
        let isNewItem = transcript.count > seenCount && last?.id != seenLastID
        seenCount = transcript.count
        seenLastID = last?.id
        guard let last else {
            hasUnseenItems = false
            return
        }
        guard isNewItem else { return }
        let isFromUser: Bool
        if case .user = last { isFromUser = true } else { isFromUser = false }
        if AgentAutoScrollPolicy.shouldFollow(isNearBottom: isFollowing, newItemIsFromUser: isFromUser) {
            isFollowing = true
            hasUnseenItems = false
            // After this update lays the new item out.
            Task { @MainActor in scrollToBottom(proxy, animated: false) }
        } else {
            hasUnseenItems = true
        }
    }

    private func resumeFollowing() {
        isFollowing = true
        hasUnseenItems = false
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        } else {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }

    private func newMessagesPill(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down")
                    .font(.system(size: pillArrowSize, weight: .semibold))
                Text("New messages")
                    .font(RemuxFont.font(.caption, weight: .medium))
            }
            .foregroundStyle(RemuxAccent.onFill)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(RemuxAccent.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent.transcript.new-messages")
    }
}
