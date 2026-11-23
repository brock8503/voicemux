import SwiftUI

/// The whole conversation: bubbles for what was said and a card for every tool call, in order.
///
/// New items scroll into view when the reader is at the bottom or just sent something
/// (`AgentAutoScrollPolicy`); a reader who scrolled up to read history stays put and gets a "New messages"
/// pill instead.
///
/// A call waiting for approval is drawn by `approvalCard` when it returns a view, and as a plain tool card
/// otherwise.
struct AgentTranscriptView: View {
    @ObservedObject var session: AgentSession
    let approvalCard: (AgentToolRecord) -> AnyView?

    @State private var isNearBottom = true
    @State private var hasUnseenItems = false
    @State private var width: CGFloat = 0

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
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .onScrollGeometryChange(for: Bool.self, of: Self.isNearBottom) { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom { hasUnseenItems = false }
            }
            .onChange(of: session.transcript) { old, new in
                transcriptChanged(from: old, to: new, proxy: proxy)
            }
            .overlay(alignment: .bottom) {
                if hasUnseenItems {
                    newMessagesPill { scrollToBottom(proxy, animated: true) }
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }
            }
            .accessibilityIdentifier("agent.transcript")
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

    /// Follows a new or growing last item when the policy says to; otherwise flags a new one as unseen.
    private func transcriptChanged(from old: [AgentTranscriptItem], to new: [AgentTranscriptItem], proxy: ScrollViewProxy) {
        guard let last = new.last else {
            hasUnseenItems = false
            return
        }
        let isNewItem = !old.contains { $0.id == last.id }
        guard isNewItem || old.last != last else { return }
        let isFromUser: Bool
        if case .user = last { isFromUser = isNewItem } else { isFromUser = false }
        if AgentAutoScrollPolicy.shouldFollow(isNearBottom: isNearBottom, newItemIsFromUser: isFromUser) {
            hasUnseenItems = false
            // After this update lays the new item out.
            Task { @MainActor in scrollToBottom(proxy, animated: true) }
        } else if isNewItem {
            hasUnseenItems = true
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        hasUnseenItems = false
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
                    .font(.system(size: 10, weight: .semibold))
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
