import SwiftUI

/// The whole conversation: bubbles for what was said and a card for every tool call, in order.
///
/// The transcript follows its end until the reader drags it, and follows again once they scroll back to the
/// bottom or tap the "New messages" pill a new item brings up meanwhile. Whatever grows or changes while it
/// follows (a streaming reply, a tool's status) stays in view without animating; something the user sent
/// always brings it back to the end (`AgentAutoScrollPolicy`).
///
/// Every tool call is offered to `approvalCard` first, and drawn as a plain tool card when it returns nil: the
/// approval card takes the calls waiting for approval and those whose approval expired or was cancelled.
///
/// When the dock's "Tap to review" opened the drawer, the transcript goes to that card once it is on screen
/// (`AgentSession.reviewTargetID`) and stops following, so the card stays put until the reader moves on.
struct AgentTranscriptView: View {
    @ObservedObject var session: AgentSession
    let approvalCard: (AgentToolRecord) -> AnyView?

    /// Whether new and growing content is kept in view; only a drag by the reader clears it.
    @State private var isFollowing = true
    @State private var isNearBottom = true
    @State private var isDragging = false
    @State private var hasUnseenItems = false
    /// The items on screen as last seen, to tell a new one from other changes.
    @State private var seenIDs: Set<String> = []
    @State private var width: CGFloat = 0
    /// The height the transcript shows, under its top margin, and each approval card's height: a card taller than
    /// that is reviewed from its foot, where its buttons are (`reviewAnchor`).
    @State private var shownHeight: CGFloat = 0
    @State private var cardHeights: [String: CGFloat] = [:]
    /// The card under review until it is measured, then placed (`settleReview`); a drag lets it go.
    @State private var reviewing: AgentTranscriptReview?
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
                            .font(VoiceMuxFont.font(.footnote))
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 12)
                    }
                    ForEach(session.transcript) { item in
                        row(item)
                            .transition(.opacity)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                // A row that goes (a card resolved into another, a reply left empty) fades, and the rows
                // below slide up instead of jumping. Keyed on the rows, not their text, so a streaming
                // reply doesn't animate as it grows.
                .animation(.easeOut(duration: 0.2), value: session.transcript.map(\.id))
            }
            // On the scroll view alone, so the pill over it keeps its own identifier.
            .accessibilityIdentifier("agent.transcript")
            .agentDrawerTopFade()
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .onScrollGeometryChange(for: CGFloat.self, of: Self.shownHeight) { _, height in shownHeight = height }
            .onScrollGeometryChange(for: Bool.self, of: Self.isNearBottom) { _, nearBottom in
                isNearBottom = nearBottom
                if nearBottom, !isDragging { resumeFollowing() }
            }
            .onScrollPhaseChange { _, phase in
                isDragging = phase == .interacting
                if isDragging {
                    isFollowing = false
                    reviewing = nil
                } else if phase == .idle, isNearBottom {
                    resumeFollowing()
                }
            }
            // Any growth or change while following, from a new item to a streaming reply to a tool's status.
            // Growth only, and after this layout pass: scrolling inside the pass changes the lazy stack's
            // estimated height, which would call this again and never let layout settle (a drag of the drawer
            // hung the app this way). Shrinking needs no scroll; the bottom anchor holds.
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { old, new in
                guard isFollowing, new > old else { return }
                // Asked again when it runs: a review in between stops following and goes to its card.
                Task { @MainActor in if isFollowing { scrollToBottom(proxy, animated: false) } }
            }
            .onAppear {
                seenIDs = Set(AgentAutoScrollPolicy.shownIDs(session.transcript))
            }
            .onChange(of: session.reviewTargetID, initial: true) { _, id in
                guard id != nil else { return }
                // After this update lays the transcript out.
                Task { @MainActor in review(proxy) }
            }
            .onChange(of: reviewing.flatMap { cardHeights[$0.cardID] }) { _, _ in settleReview(proxy) }
            .onChange(of: shownHeight) { _, _ in settleReview(proxy) }
            .onChange(of: AgentAutoScrollPolicy.shownIDs(session.transcript)) { _, _ in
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
            if let card = approvalCard(record) {
                card.id(record.id)
                    .onGeometryChange(
                        for: CGFloat.self, of: { $0.size.height }, action: { cardHeights[record.id] = $0 }
                    )
            } else {
                AgentToolCardView(record: record).id(record.id)
            }
        case .divider(let id, let text):
            divider(text).id(id)
        }
    }

    /// A rule with `text` in its middle, where the conversation carried on as another.
    private func divider(_ text: String) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(VoiceMuxAppPalette.separator).frame(height: 1)
            Text(text)
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(.secondary)
                .fixedSize()
            Rectangle().fill(VoiceMuxAppPalette.separator).frame(height: 1)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("agent.transcript.divider")
    }

    private static func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        let visibleBottom = geometry.contentOffset.y + geometry.containerSize.height
        let contentBottom = geometry.contentSize.height + geometry.contentInsets.bottom
        return contentBottom - visibleBottom <= AgentAutoScrollPolicy.nearBottomThreshold
    }

    /// A new item on screen: follows when the policy says to, otherwise flags it as unseen.
    private func transcriptChanged(proxy: ScrollViewProxy) {
        let transcript = session.transcript
        let arrival = AgentAutoScrollPolicy.arrival(in: transcript, seen: seenIDs, isFollowing: isFollowing)
        seenIDs = Set(AgentAutoScrollPolicy.shownIDs(transcript))
        guard !seenIDs.isEmpty else {
            hasUnseenItems = false
            return
        }
        switch arrival {
        case .nothingNew:
            break
        case .follow:
            isFollowing = true
            hasUnseenItems = false
            // After this update lays the new item out.
            Task { @MainActor in scrollToBottom(proxy, animated: false) }
        case .unseen:
            hasUnseenItems = true
        }
    }

    /// Goes to the card the dock asked for, stops following so it stays there, and clears the request.
    private func review(_ proxy: ScrollViewProxy) {
        guard let id = session.reviewTargetID else { return }
        session.reviewTargetID = nil
        guard session.transcript.contains(where: { $0.id == id }) else { return }
        isFollowing = false
        // The top first, so the card is laid out and measured; one taller than the transcript shows then goes to
        // its foot, so its buttons aren't left under the composer (at the largest text sizes, upright). Its
        // height can come a frame or more later (tf113: 1 run in 2 stayed at the top), so it waits for it.
        proxy.scrollTo(id, anchor: .top)
        let review = AgentTranscriptReview(cardID: id)
        reviewing = review
        settleReview(proxy)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if reviewing == review { reviewing = nil }
        }
    }

    /// Places the card under review once both it and the transcript are measured.
    private func settleReview(_ proxy: ScrollViewProxy) {
        guard let id = reviewing?.cardID, let cardHeight = cardHeights[id], shownHeight > 0 else { return }
        reviewing = nil
        proxy.scrollTo(id, anchor: Self.reviewAnchor(cardHeight: cardHeight, shownHeight: shownHeight))
    }

    /// Where a reviewed card goes: its title at the top when it fits, else its foot, with its buttons, at the
    /// bottom. The AX XXXL sweep (2026-12-14) found Run and Don't Run under the composer, a 200 pt transcript showing
    /// only the top of the card.
    static func reviewAnchor(cardHeight: CGFloat?, shownHeight: CGFloat) -> UnitPoint {
        guard let cardHeight, shownHeight > 0, cardHeight > shownHeight else { return .top }
        return .bottom
    }

    private static func shownHeight(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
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
                    .font(VoiceMuxFont.font(.caption, weight: .medium))
            }
            .foregroundStyle(AgentAccent.onFill)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(AgentAccent.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agent.transcript.new-messages")
    }
}
