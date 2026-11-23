import Combine
import SwiftUI

/// What the approval cards show and the answers they give, kept apart from the cards' views, which the
/// transcript makes and drops as it scrolls.
///
/// Each request's copy is taken when it first reaches the queue (window names, the pane's directory), so the
/// card keeps saying what it said after the request leaves the queue, as an expired one does. A tap takes the
/// card's buttons away at once and asks the coordinator, which acts once whatever else is tapped meanwhile.
///
/// MCP requests (`isMCP`) get the same card and go through the coordinator the same way. A call the agent's
/// host server asks about without a request in the queue (`AgentSession`'s MCP records) has nothing here to
/// approve, so it stays a plain tool card until plan 11 gives it an answer path.
@MainActor final class AgentApprovalCardStore: ObservableObject {
    struct Content: Equatable {
        let toolName: String
        let title: String
        /// The exact text or command, as the router escaped it.
        let detail: String
        let location: String?
        let confirmVerb: String
        let isMCP: Bool
    }

    enum State: Equatable {
        /// Waiting for the user: the buttons work.
        case pending
        /// Tapped, waiting for the coordinator: the buttons are off.
        case answering
        /// Not answered in time; the agent was told.
        case expired
        /// Its conversation ended first; nothing ran or was sent.
        case cancelled
    }

    @Published private(set) var contents: [String: Content] = [:]
    @Published private(set) var answering: Set<String> = []

    private let coordinator: AgentApprovalCoordinator
    private let screen: @MainActor () -> AgentScreenState
    private var observations: [AnyCancellable] = []

    init(
        center: AgentApprovalCenter,
        coordinator: AgentApprovalCoordinator,
        screen: @escaping @MainActor () -> AgentScreenState
    ) {
        self.coordinator = coordinator
        self.screen = screen
        observations = [
            center.$pending.sink { [weak self] in self?.remember($0) },
            coordinator.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
        ]
    }

    func content(for id: String) -> Content? {
        contents[id]
    }

    /// How the card for `record` stands, or nil when `record` is drawn as a plain tool card: answered, or never
    /// a request in the queue.
    func state(for record: AgentToolRecord) -> State? {
        guard contents[record.id] != nil else { return nil }
        if coordinator.expired.contains(record.id) { return .expired }
        if coordinator.cancelled.contains(record.id) { return .cancelled }
        guard record.status == .awaitingApproval else { return nil }
        return answering.contains(record.id) ? .answering : .pending
    }

    func approve(_ id: String) {
        answer(id) { await $0.approve(id) }
    }

    func deny(_ id: String) {
        answer(id) { await $0.deny(id) }
    }

    private func answer(_ id: String, _ act: @escaping @MainActor (AgentApprovalCoordinator) async -> Void) {
        guard contents[id] != nil, !answering.contains(id),
              !coordinator.expired.contains(id), !coordinator.cancelled.contains(id) else { return }
        answering.insert(id)
        let coordinator = self.coordinator
        Task { @MainActor [weak self] in
            await act(coordinator)
            self?.answering.remove(id)
        }
    }

    private func remember(_ pending: [AgentApprovalRequest]) {
        let screen = self.screen()
        for request in pending where contents[request.id] == nil {
            contents[request.id] = Content(
                toolName: request.toolName,
                title: AgentApprovalCopy.title(for: request, screen: screen),
                detail: request.detail,
                location: AgentApprovalCopy.location(for: request, screen: screen),
                confirmVerb: AgentApprovalCopy.confirmVerb(for: request),
                isMCP: request.isMCP
            )
        }
    }
}

/// The card for a call waiting for approval, in the transcript where its tool card would be: what it will do,
/// the exact text or command, where, and Deny and the confirm verb ("Run", "Close", "Kill"). Outlined in the
/// theme's palette 3, as the target is outlined in the terminal behind the drawer.
struct AgentApprovalCardView: View {
    let record: AgentToolRecord
    @ObservedObject var store: AgentApprovalCardStore

    @Environment(\.remuxAppTheme) private var environmentTheme
    @ScaledMetric(relativeTo: .footnote) private var buttonHeight: CGFloat = 30
    private var theme: TerminalTheme { environmentTheme ?? .ghosttyDefault }

    var body: some View {
        if let content = store.content(for: record.id), let state = store.state(for: record) {
            card(content, state: state)
        }
    }

    private func card(_ content: AgentApprovalCardStore.Content, state: AgentApprovalCardStore.State) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let id = "agent.approval.\(record.id)"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(content.toolName)
                    .font(RemuxFont.font(.caption2))
                    .foregroundStyle(ink(.palette(6)))
                    .lineLimit(1)
                Spacer(minLength: 0)
                statusPill(state)
            }
            Text(content.title)
                .font(RemuxFont.font(.footnote, weight: .semibold))
                .foregroundStyle(foreground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(id).title")
            if !content.detail.isEmpty {
                Text(content.detail)
                    .font(RemuxFont.font(.footnote))
                    .foregroundStyle(foreground)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).detail")
            }
            if let location = content.location {
                Text(location)
                    .font(RemuxFont.font(.caption2))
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
        .background(shape.fill(RemuxAppPalette.rowIconSurface))
        .overlay(shape.strokeBorder(theme.paletteColor(3).opacity(state == .pending || state == .answering ? 1 : 0.5), lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private func buttons(_ content: AgentApprovalCardStore.Content, state: AgentApprovalCardStore.State, id: String) -> some View {
        let isEnabled = state == .pending
        let accent = theme.paletteColor(3)
        let buttonShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button {
                store.deny(record.id)
            } label: {
                Text("Deny")
                    .font(RemuxFont.font(.footnote, weight: .medium))
                    .foregroundStyle(ink(.palette(3)))
                    .padding(.horizontal, 14)
                    .frame(minHeight: buttonHeight)
                    .overlay(buttonShape.strokeBorder(accent, lineWidth: 1))
                    .contentShape(buttonShape)
            }
            .accessibilityIdentifier("\(id).deny")
            Button {
                store.approve(record.id)
            } label: {
                Text(content.confirmVerb)
                    .font(RemuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(Color(uiColor: AgentCaptionInk.inkOnPalette(3, theme: theme)))
                    .padding(.horizontal, 16)
                    .frame(minHeight: buttonHeight)
                    .background(buttonShape.fill(accent))
                    .contentShape(buttonShape)
            }
            .accessibilityIdentifier("\(id).run")
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }

    private func statusPill(_ state: AgentApprovalCardStore.State) -> some View {
        let (label, tone): (String, AgentCaptionInk.Tone) = switch state {
        case .pending, .answering: (AgentHighlight.approvalLabel, .palette(3))
        case .expired: ("Expired", .secondary)
        case .cancelled: ("Cancelled", .secondary)
        }
        let surface = AgentCaptionInk.Surface.toolCard(tint: tone)
        return Text(label)
            .font(RemuxFont.font(.caption2))
            .foregroundStyle(AgentCaptionInk.color(tone, on: surface, theme: theme))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color(uiColor: AgentCaptionInk.surfaceColor(surface, theme: theme)))
            )
            .accessibilityIdentifier("agent.approval.\(record.id).status")
    }

    /// The theme's own text colour, for what the card says will happen.
    private var foreground: Color { Color(uiColor: UIColor(remuxHex: theme.terminalForegroundHex)) }

    private func ink(_ tone: AgentCaptionInk.Tone) -> Color {
        AgentCaptionInk.color(tone, on: .toolCard(tint: nil), theme: theme)
    }
}
