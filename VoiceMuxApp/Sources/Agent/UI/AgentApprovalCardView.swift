import Combine
import SwiftUI

/// What the approval cards show and the answers they give, kept apart from the cards' views, which the
/// transcript makes and drops as it scrolls.
///
/// Each request's copy is taken when it reaches the queue (window names, the pane's directory), so the card
/// keeps saying what it said after the request leaves the queue, as an expired one does. Copy is kept per
/// conversation and call id, taken again whenever a waiting request under that key differs from the one it was
/// taken from (an agent may reuse a call id), and dropped when a new conversation starts, so a card always
/// shows the request that its Run would approve. Run and Deny act only while the request they were shown for
/// is the one waiting, and pass that request to the coordinator, which checks it again before it acts. Copy
/// taken again in place gives the card a new `identity`, so the view (and VoiceOver's focus on it) starts over,
/// and holds Run again. A request reaching the queue is announced to VoiceOver as "Approval needed: <title>".
///
/// A tap takes the card's buttons away at once and asks the coordinator, which acts once whatever else is
/// tapped meanwhile; an approved call reads "running…" until it is answered. Run ignores taps for `runHold`
/// after a card first shows, after its copy is replaced, and after the dock's "Tap to review" scrolls to it, so a
/// tap meant for what was there before can't approve it.
///
/// MCP requests (`isMCP`), which `AgentSession` queues for each call the agent's host server holds, get the same
/// card, Run and Deny included, and go through the coordinator the same way, which answers the host server
/// instead of running anything. Their ids are `AgentMCP.recordID` of the call id ("mcp:t9"), as their transcript
/// records' are, so an MCP call and a client call the agent gave the same id keep apart cards. Their location
/// line names the tmux target and the host server from Settings ("in work:1 on mac-mini via host server"). A record awaiting approval with no request in
/// the queue has nothing here to approve, so it stays a plain tool card.
@MainActor final class AgentApprovalCardStore: ObservableObject {
    struct Content: Equatable {
        let toolName: String
        let title: String
        /// The exact text or command, as the router escaped it.
        let detail: String
        let location: String?
        let confirmVerb: String
        let isMCP: Bool

        /// The detail as the card shows it (`AgentApprovalCopy.shownDetail`).
        var shownDetail: String {
            AgentApprovalCopy.shownDetail(toolName: toolName, title: title, detail: detail)
        }

        /// What VoiceOver and UI tests read on the Run button: the verb and the exact text it runs.
        var runLabel: String { detail.isEmpty ? confirmVerb : "\(confirmVerb): \(detail)" }
    }

    enum State: Equatable {
        /// Waiting for the user: the buttons work.
        case pending
        /// Tapped, waiting for the coordinator: the buttons are off.
        case answering
        /// Approved, its call running: the buttons are off.
        case running
        /// Not answered in time; the agent was told.
        case expired
        /// Its conversation ended first; nothing ran or was sent.
        case cancelled
    }

    /// How long Run ignores taps after its card first shows or is scrolled to.
    static let runHold: Duration = .milliseconds(400)

    private struct Key: Hashable {
        let conversation: Int
        let id: String
    }

    /// The copy and the call it was taken from.
    private struct Entry {
        let content: Content
        let call: AgentToolCall
        let detail: String
        /// Counts the times copy was taken under this key, for the card's view identity.
        let generation: Int
    }

    static let approvalNeededPrefix = "Approval needed: "

    @Published private var entries: [Key: Entry] = [:]
    @Published private var answering: Set<Key> = []
    private var runHeldUntil: [Key: ContinuousClock.Instant] = [:]

    private let center: AgentApprovalCenter
    private let coordinator: AgentApprovalCoordinator
    private let session: AgentSession
    private let screen: @MainActor () -> AgentScreenState
    private let now: @MainActor () -> ContinuousClock.Instant
    private let announce: @MainActor (String) -> Void
    /// The conversation the transcript shows: the one last launched. Ending a conversation counts a new one in
    /// `AgentSession`, but its transcript and cards stay until the next launch.
    private var conversation: Int
    private var reviewing: String?
    private var observations: [AnyCancellable] = []

    init(
        center: AgentApprovalCenter,
        coordinator: AgentApprovalCoordinator,
        session: AgentSession,
        screen: @escaping @MainActor () -> AgentScreenState,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        announce: @escaping @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) {
        self.center = center
        self.coordinator = coordinator
        self.session = session
        self.screen = screen
        self.now = now
        self.announce = announce
        self.conversation = session.conversation
        // `@Published` announces a value before it lands; each handler works from the announced value.
        observations = [
            center.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
            center.$pending.sink { [weak self] in self?.remember($0) },
            coordinator.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
            session.$phase.sink { [weak self] in self?.phaseChanged($0) },
            session.$reviewTargetID.sink { [weak self] in self?.reviewTargetChanged($0) },
        ]
    }

    func content(for id: String) -> Content? {
        entries[key(id)]?.content
    }

    /// The card's view identity: it changes whenever the card's copy is taken again for a new request.
    func identity(for id: String) -> String {
        let key = key(id)
        return "\(key.conversation).\(entries[key]?.generation ?? 0).\(id)"
    }

    /// How the card for `record` stands, or nil when `record` is drawn as a plain tool card: answered, or never
    /// a request in the queue.
    func state(for record: AgentToolRecord) -> State? {
        let key = key(record.id)
        guard entries[key] != nil else { return nil }
        if coordinator.isExpired(record.id, in: key.conversation) { return .expired }
        if coordinator.isCancelled(record.id, in: key.conversation) { return .cancelled }
        guard record.status == .awaitingApproval else { return nil }
        if coordinator.isRunning(record.id, in: key.conversation) { return .running }
        return answering.contains(key) ? .answering : .pending
    }

    /// Whether Run would take a tap now: the card's request is waiting and its hold has passed.
    func acceptsRun(_ id: String) -> Bool {
        let key = key(id)
        guard canAnswer(key) else { return false }
        return runHeldUntil[key].map { now() >= $0 } ?? true
    }

    /// Called when the card for `id` shows; the first time, Run is held for `runHold`.
    func cardAppeared(_ id: String) {
        let key = key(id)
        guard entries[key] != nil, runHeldUntil[key] == nil else { return }
        runHeldUntil[key] = now() + Self.runHold
    }

    func approve(_ id: String) {
        guard acceptsRun(id) else { return }
        answer(key(id)) { await $0.approve($1) }
    }

    func deny(_ id: String) {
        answer(key(id)) { await $0.deny($1) }
    }

    // MARK: Private

    private func key(_ id: String) -> Key {
        Key(conversation: conversation, id: id)
    }

    /// The request shown under `key` is the one waiting, and nobody has answered it.
    private func canAnswer(_ key: Key) -> Bool {
        guard let entry = entries[key], !answering.contains(key),
              !coordinator.isExpired(key.id, in: key.conversation), !coordinator.isCancelled(key.id, in: key.conversation),
              let waiting = center.pending.first(where: { $0.id == key.id }),
              waiting.conversation == key.conversation, waiting.call == entry.call, waiting.detail == entry.detail
        else { return false }
        return true
    }

    /// Hands the coordinator the request the card shows, so it acts only if that is still the one waiting.
    private func answer(
        _ key: Key,
        _ act: @escaping @MainActor (AgentApprovalCoordinator, AgentApprovalCoordinator.Expected) async -> Void
    ) {
        guard canAnswer(key), let entry = entries[key] else { return }
        answering.insert(key)
        let coordinator = self.coordinator
        let expected = AgentApprovalCoordinator.Expected(
            id: key.id, conversation: key.conversation, call: entry.call, detail: entry.detail
        )
        Task { @MainActor [weak self] in
            await act(coordinator, expected)
            self?.answering.remove(key)
        }
    }

    private func remember(_ pending: [AgentApprovalRequest]) {
        let screen = self.screen()
        for request in pending {
            let key = Key(conversation: request.conversation, id: request.id)
            let previous = entries[key]
            if let previous, previous.call == request.call, previous.detail == request.detail { continue }
            let title = AgentApprovalCopy.title(for: request, screen: screen)
            entries[key] = Entry(
                content: Content(
                    toolName: request.toolName,
                    title: title,
                    detail: request.detail,
                    location: AgentApprovalCopy.location(for: request, screen: screen),
                    confirmVerb: AgentApprovalCopy.confirmVerb(for: request),
                    isMCP: request.isMCP
                ),
                call: request.call,
                detail: request.detail,
                generation: (previous?.generation ?? 0) + 1
            )
            answering.remove(key)
            // A card whose copy changed under the user's finger holds Run again; a new card holds it when it shows.
            runHeldUntil[key] = previous == nil ? nil : now() + Self.runHold
            if request.conversation == session.conversation { announce(Self.approvalNeededPrefix + title) }
        }
    }

    /// A new conversation drops what the last one's cards said, as the coordinator drops its expired and
    /// cancelled marks. A launch counts its conversation before it announces `.connecting`.
    private func phaseChanged(_ phase: AgentPhase) {
        guard phase == .connecting || phase == .live, session.conversation != conversation else { return }
        conversation = session.conversation
        entries = entries.filter { $0.key.conversation == conversation }
        answering = answering.filter { $0.conversation == conversation }
        runHeldUntil = runHeldUntil.filter { $0.key.conversation == conversation }
    }

    /// The transcript clears `reviewTargetID` as it scrolls to the card; Run is held from then.
    private func reviewTargetChanged(_ id: String?) {
        defer { reviewing = id }
        guard id == nil, let reviewed = reviewing else { return }
        let key = key(reviewed)
        guard entries[key] != nil else { return }
        runHeldUntil[key] = now() + Self.runHold
    }
}

/// The transcript's row for a tool call: the approval card while the store has one for it, otherwise the plain
/// tool card. It observes the store, and through it the approval queue, so the card comes and goes whichever
/// of the record and the queue changes first.
struct AgentApprovalCardSlot: View {
    let record: AgentToolRecord
    @ObservedObject var store: AgentApprovalCardStore

    var body: some View {
        if store.state(for: record) != nil {
            // A new identity when the copy is replaced, so VoiceOver doesn't stay on a Run that changed.
            AgentApprovalCardView(record: record, store: store)
                .id(store.identity(for: record.id))
        } else {
            AgentToolCardView(record: record)
        }
    }
}

/// The card for a call waiting for approval, in the transcript where its tool card would be: what it will do,
/// the exact text or command, where, and Deny and the confirm verb ("Run", "Close", "Kill"). Outlined in the
/// theme's palette 3, as the target is outlined in the terminal behind the drawer.
struct AgentApprovalCardView: View {
    let record: AgentToolRecord
    @ObservedObject var store: AgentApprovalCardStore

    @Environment(\.voicemuxAppTheme) private var environmentTheme
    @ScaledMetric(relativeTo: .footnote) private var buttonHeight: CGFloat = 30
    private var theme: TerminalTheme { environmentTheme ?? TerminalSettings.default.theme }

    var body: some View {
        if let content = store.content(for: record.id), let state = store.state(for: record) {
            card(content, state: state)
        }
    }

    private func card(_ content: AgentApprovalCardStore.Content, state: AgentApprovalCardStore.State) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let id = "agent.approval.\(record.id)"
        return VStack(alignment: .leading, spacing: 5) {
            // The title says what the call will do in plain words, so the tool's API name isn't shown over it.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.title)
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).title")
                Spacer(minLength: 0)
                statusPill(state)
            }
            if !content.shownDetail.isEmpty {
                Text(content.shownDetail)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(foreground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).detail")
            }
            if let location = content.location {
                Text(location)
                    .font(VoiceMuxFont.font(.caption))
                    .foregroundStyle(ink(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).location")
            }
            buttons(content, state: state, id: id)
                .padding(.top, 3)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(VoiceMuxAppPalette.rowIconSurface))
        .background(shape.fill(theme.paletteColor(3).opacity(0.08)))
        .overlay(shape.strokeBorder(theme.paletteColor(3).opacity(state == .expired || state == .cancelled ? 0.5 : 1), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
        .onAppear { store.cardAppeared(record.id) }
    }

    private func buttons(_ content: AgentApprovalCardStore.Content, state: AgentApprovalCardStore.State, id: String) -> some View {
        let isEnabled = state == .pending
        let accent = theme.paletteColor(3)
        let buttonShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        // Two equal buttons across the card, so the decision is as prominent as the request.
        return HStack(spacing: 8) {
            Button {
                store.deny(record.id)
            } label: {
                Text("Deny")
                    .font(VoiceMuxFont.font(.footnote, weight: .medium))
                    .foregroundStyle(ink(.palette(3)))
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
                    .overlay(buttonShape.strokeBorder(accent, lineWidth: 1))
                    .contentShape(buttonShape)
            }
            .accessibilityIdentifier("\(id).deny")
            Button {
                store.approve(record.id)
            } label: {
                Text(content.confirmVerb)
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(Color(uiColor: AgentCaptionInk.inkOnPalette(3, theme: theme)))
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
                    .background(buttonShape.fill(accent))
                    .contentShape(buttonShape)
            }
            .accessibilityLabel(content.runLabel)
            .accessibilityIdentifier("\(id).run")
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }

    private func statusPill(_ state: AgentApprovalCardStore.State) -> some View {
        let (label, tone): (String, AgentCaptionInk.Tone) = switch state {
        case .pending, .answering: (AgentHighlight.approvalLabel, .palette(3))
        case .running: (Self.runningLabel, .palette(3))
        case .expired: ("Expired", .secondary)
        case .cancelled: ("Cancelled", .secondary)
        }
        let surface = AgentCaptionInk.Surface.toolCard(tint: tone)
        return Text(label)
            .font(VoiceMuxFont.font(.caption2))
            .foregroundStyle(AgentCaptionInk.color(tone, on: surface, theme: theme))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(uiColor: AgentCaptionInk.surfaceColor(surface, theme: theme)))
            )
            .accessibilityIdentifier("agent.approval.\(record.id).status")
    }

    static let runningLabel = "running…"

    /// The theme's own text colour, for what the card says will happen.
    private var foreground: Color { Color(uiColor: UIColor(voicemuxHex: theme.terminalForegroundHex)) }

    private func ink(_ tone: AgentCaptionInk.Tone) -> Color {
        AgentCaptionInk.color(tone, on: .toolCard(tint: nil), theme: theme)
    }
}
