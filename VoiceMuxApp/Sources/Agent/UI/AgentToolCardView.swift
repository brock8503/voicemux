import SwiftUI

/// A tool call in the expanded transcript: its name, a status pill, its arguments (three lines until "Show
/// more"), and why it failed when it did.
struct AgentToolCardView: View {
    let record: AgentToolRecord

    @Environment(\.voicemuxAppTheme) private var environmentTheme
    @Environment(\.agentActions) private var actions
    @State private var isExpanded = false
    /// The collapsed summary's height and the height it would need unlimited; a taller full height means
    /// three lines cut off text that wrapped past them.
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var isClipped: Bool { fullHeight > limitedHeight + 0.5 }

    private var model: AgentToolCardModel { AgentToolCardModel(record, action: actions.last { $0.id == record.id }) }
    private var theme: TerminalTheme { environmentTheme ?? TerminalSettings.default.theme }

    var body: some View {
        let model = model
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.title)
                    .fontWeight(.medium)
                    .foregroundStyle(ink(.palette(6)))
                    .lineLimit(1)
                Spacer(minLength: 0)
                statusPill(model)
            }
            summary(model)
            if case .failed(let message) = record.status, !message.isEmpty {
                Text(message)
                    .foregroundStyle(ink(.secondary))
                    .accessibilityIdentifier("agent.tool.\(record.id).failure")
            }
        }
        .font(VoiceMuxFont.font(.caption))
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(VoiceMuxAppPalette.rowIconSurface))
        .overlay(shape.strokeBorder(VoiceMuxAppPalette.separator, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.tool.\(record.id)")
    }

    @ViewBuilder
    private func summary(_ model: AgentToolCardModel) -> some View {
        if isExpanded {
            Text(record.summary)
                .foregroundStyle(ink(.secondary))
                .textSelection(.enabled)
            showButton("Show less")
        } else if !model.summaryLines.isEmpty {
            let collapsed = model.summaryLines.joined(separator: "\n")
            Text(collapsed)
                .foregroundStyle(ink(.secondary))
                .lineLimit(AgentToolCardModel.maxSummaryLines)
                .truncationMode(.tail)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { limited in
                    limitedHeight = limited
                }
                .background(alignment: .topLeading) {
                    // The same text unlimited, unseen, to tell whether three lines cut it off.
                    Text(collapsed)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { full in
                            fullHeight = full
                        }
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("agent.tool.\(record.id).summary")
            if model.isTruncated || isClipped {
                showButton("Show more")
            }
        }
    }

    private func showButton(_ title: String) -> some View {
        Button(title) { isExpanded.toggle() }
            .buttonStyle(.plain)
            .foregroundStyle(ink(.accent))
            .accessibilityIdentifier("agent.tool.\(record.id).more")
    }

    private func statusPill(_ model: AgentToolCardModel) -> some View {
        let tone = statusTone(model.statusRole)
        let surface = AgentCaptionInk.Surface.toolCard(tint: tone)
        return Text(model.statusLabel)
            .foregroundStyle(AgentCaptionInk.color(tone, on: surface, theme: theme))
            .font(VoiceMuxFont.font(.caption2, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(uiColor: AgentCaptionInk.surfaceColor(surface, theme: theme)))
            )
            .accessibilityIdentifier("agent.tool.\(record.id).status")
    }

    /// Caption text on the card, legible on it in every theme.
    private func ink(_ tone: AgentCaptionInk.Tone) -> Color {
        AgentCaptionInk.color(tone, on: .toolCard(tint: nil), theme: theme)
    }

    private func statusTone(_ role: AgentToolCardModel.StatusRole) -> AgentCaptionInk.Tone {
        switch role {
        case .running: .palette(6)
        case .done: .palette(2)
        case .failed: .palette(1)
        case .approval: .palette(3)
        case .denied: .secondary
        }
    }
}
