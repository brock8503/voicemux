import SwiftUI

/// A tool call in the expanded transcript: its name, a status pill, its arguments (three lines until "Show
/// more"), and why it failed when it did.
struct AgentToolCardView: View {
    let record: AgentToolRecord

    @Environment(\.remuxAppTheme) private var environmentTheme
    @Environment(\.displayScale) private var displayScale
    @State private var isExpanded = false
    /// The collapsed summary's height and the height it would need unlimited; a taller full height means
    /// three lines cut off text that wrapped past them.
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var isClipped: Bool { fullHeight > limitedHeight + 0.5 }

    private var model: AgentToolCardModel { AgentToolCardModel(record) }
    private var theme: TerminalTheme { environmentTheme ?? .ghosttyDefault }

    var body: some View {
        let model = model
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.title)
                    .foregroundStyle(theme.paletteColor(6))
                    .lineLimit(1)
                Spacer(minLength: 0)
                statusPill(model)
            }
            summary(model)
            if case .failed(let message) = record.status, !message.isEmpty {
                Text(message)
                    .foregroundStyle(RemuxAppPalette.sectionHeader)
                    .accessibilityIdentifier("agent.tool.\(record.id).failure")
            }
        }
        .font(RemuxFont.font(.caption2))
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(RemuxAppPalette.rowIconSurface))
        .overlay(shape.strokeBorder(RemuxAppPalette.separator, lineWidth: 1 / max(displayScale, 1)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent.tool.\(record.id)")
    }

    @ViewBuilder
    private func summary(_ model: AgentToolCardModel) -> some View {
        if isExpanded {
            Text(record.summary)
                .foregroundStyle(RemuxAppPalette.sectionHeader)
                .textSelection(.enabled)
            showButton("Show less")
        } else if !model.summaryLines.isEmpty {
            let collapsed = model.summaryLines.joined(separator: "\n")
            Text(collapsed)
                .foregroundStyle(RemuxAppPalette.sectionHeader)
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
            .foregroundStyle(RemuxAccent.fill)
            .accessibilityIdentifier("agent.tool.\(record.id).more")
    }

    private func statusPill(_ model: AgentToolCardModel) -> some View {
        let color = statusColor(model.statusRole)
        return Text(model.statusLabel)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color.opacity(0.15)))
            .accessibilityIdentifier("agent.tool.\(record.id).status")
    }

    private func statusColor(_ role: AgentToolCardModel.StatusRole) -> Color {
        switch role {
        case .running: RemuxAccent.fill
        case .done: theme.paletteColor(2)
        case .failed: theme.paletteColor(1)
        case .approval: theme.paletteColor(3)
        case .denied: RemuxAppPalette.sectionHeader.color(for: environmentTheme)
        }
    }
}
