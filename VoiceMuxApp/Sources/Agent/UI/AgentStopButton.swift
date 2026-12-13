import SwiftUI

/// Where the terminal toolbar's compose key is across the screen, so the agent's stop X can stand over it.
@MainActor @Observable final class AgentStopColumn {
    static let shared = AgentStopColumn()
    /// The compose key's centre in global points; nil until a toolbar has laid one out.
    var composeKeyMidX: CGFloat?
    /// The dock's orb's centre in global points, laid out even while the drawer covers it.
    var dockOrbMidX: CGFloat?

    /// The dock's gap from its X (over the compose key) to its orb, centre to centre, which the drawer's X keeps
    /// from its own orb.
    var dockGap: CGFloat? {
        guard let composeKeyMidX, let dockOrbMidX else { return nil }
        return dockOrbMidX - composeKeyMidX
    }

    /// A key's centre from its frame, which also takes touches over `leadingInset` of the group before it.
    nonisolated static func keyMidX(frameMinX: CGFloat, leadingInset: CGFloat, keyWidth: CGFloat) -> CGFloat {
        frameMinX + leadingInset + keyWidth / 2
    }
}

extension View {
    /// Tells the agent's stop X where this compose key is.
    func agentStopColumnSource(leadingInset: CGFloat, keyWidth: CGFloat) -> some View {
        onGeometryChange(for: CGFloat.self) { proxy in
            let minX = proxy.frame(in: .global).minX
            return AgentStopColumn.keyMidX(frameMinX: minX, leadingInset: leadingInset, keyWidth: keyWidth)
        } action: { midX in
            AgentStopColumn.shared.composeKeyMidX = midX
        }
    }
}

/// Ends the agent's conversation: a bare red X beside the orb, while the conversation is live or connecting. It
/// takes touches over its own slot beside the orb, never the orb's, and its glyph stands in the column over the
/// terminal toolbar's compose key, so the drawer's, the dock's and the collapsed dock's X line up.
struct AgentStopButton: View {
    @ObservedObject var session: AgentSession
    let identifier: String
    var width: CGFloat = 44
    var height: CGFloat = 44
    /// Where its glyph's centre goes, in global points; nil leaves it in its slot.
    var column: CGFloat?
    @Environment(\.voicemuxAppTheme) private var theme
    /// In standby the X stops the check-ins instead (`AgentCheckInScheduler`).
    @Environment(\.agentCheckIn) private var checkIn
    @State private var slotMidX: CGFloat?

    static func isShown(_ phase: AgentPhase) -> Bool {
        phase == .live || phase == .connecting
    }

    /// How far the glyph moves from its slot's centre to `column`, staying within the slot.
    static func glyphShift(column: CGFloat?, slotMidX: CGFloat?, slotWidth: CGFloat) -> CGFloat {
        guard let column, let slotMidX else { return 0 }
        return min(max(column - slotMidX, -slotWidth / 2), slotWidth / 2)
    }

    var body: some View {
        let standingBy = checkIn?.isStandingBy == true && !Self.isShown(session.phase)
        if Self.isShown(session.phase) || standingBy {
            Button {
                if standingBy { checkIn?.stop() } else {
                    // Ending a check-in's call before it's live stops checking in, rather than count as unanswered.
                    if checkIn?.isOpeningCheckIn == true { checkIn?.stop() }
                    Task { await session.end() }
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    // Red, as the voice screen's End.
                    .foregroundStyle((theme ?? TerminalSettings.default.theme).paletteColor(1))
                    .offset(x: Self.glyphShift(column: column, slotMidX: slotMidX, slotWidth: width))
                    .frame(width: width, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { slotMidX = $0 }
            .accessibilityLabel(standingBy ? "Stop checking in" : "End conversation")
            .accessibilityIdentifier(standingBy ? identifier + ".standby" : identifier)
        }
    }
}

/// The dock's orb with the stop X just inward of it, over the terminal toolbar's compose key.
struct AgentStopBesideOrb<Orb: View>: View {
    @ObservedObject var session: AgentSession
    @ViewBuilder let orb: () -> Orb

    var body: some View {
        HStack(spacing: 0) {
            AgentStopButton(
                session: session, identifier: "agent.dock.stop", height: AgentOrbButtonMetrics.target.height,
                column: AgentStopColumn.shared.composeKeyMidX
            )
            orb()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: {
                    AgentStopColumn.shared.dockOrbMidX = $0
                }
        }
    }
}

/// The drawer's top-right row: the stop X, then the orb, the X as far from the orb as the dock's is from its own.
struct AgentDrawerOrbRow<Orb: View>: View {
    @ObservedObject var session: AgentSession
    @ViewBuilder let orb: () -> Orb
    @State private var orbMidX: CGFloat?

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            AgentStopButton(
                session: session, identifier: "agent.drawer.stop", height: AgentOrbButtonMetrics.target.height,
                column: orbMidX.flatMap { mid in AgentStopColumn.shared.dockGap.map { mid - $0 } }
            )
            orb()
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { orbMidX = $0 }
        }
        .padding(.horizontal, TerminalSelectionSheetLayout.horizontalContentPadding - 8)
        .background(alignment: .trailing) { controlsFade }
    }

    /// The sheet's material behind the X and the orb, clear at its leading end: the transcript scrolls up under
    /// the row, and a card's status there read through the controls. Text clear of them still shows beside them.
    private var controlsFade: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(
                LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .mask(
                    LinearGradient(
                        stops: [.init(color: .black, location: 0.6), .init(color: .clear, location: 1)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .frame(width: Self.controlsFadeWidth)
            .padding(.top, -6)
            .padding(.bottom, -18)
            .ignoresSafeArea(.container, edges: .trailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Wide enough for the X, the gap and the orb, with the fade-in ahead of them.
    static var controlsFadeWidth: CGFloat { 190 }
}
