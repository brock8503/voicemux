import SwiftUI

/// What the agent can see right now, as small chips: the server, the session and the focused pane with its
/// program. On Home there is only a `home` chip.
struct AgentContextChips: View {
    let context: AgentContextSnapshot

    @Environment(\.voicemuxAppTheme) private var theme
    @Environment(\.displayScale) private var displayScale

    struct Chip: Equatable, Identifiable {
        let label: String
        let value: String?
        var id: String { label }
    }

    static func chips(for context: AgentContextSnapshot) -> [Chip] {
        var chips: [Chip] = []
        if let server = context.server { chips.append(Chip(label: "server", value: server)) }
        if let session = context.session { chips.append(Chip(label: "session", value: session)) }
        if let pane = context.pane {
            let value = [pane, context.paneCommand].compactMap { $0 }.joined(separator: " ")
            chips.append(Chip(label: "pane", value: value))
        }
        if chips.isEmpty { chips.append(Chip(label: context.screen, value: nil)) }
        return chips
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Self.chips(for: context)) { chip in
                    chipView(chip)
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent context")
        .accessibilityIdentifier("agent.context")
    }

    private func chipView(_ chip: Chip) -> some View {
        let shape = Capsule(style: .continuous)
        return HStack(spacing: 4) {
            Text(chip.label)
                .foregroundStyle(AgentCaptionInk.color(.secondary, on: .drawer, theme: theme))
            if let value = chip.value {
                Text(value)
                    .foregroundStyle(AgentCaptionInk.color(.palette(2), on: .drawer, theme: theme))
            }
        }
        .font(VoiceMuxFont.font(.caption))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .overlay(shape.strokeBorder(VoiceMuxAppPalette.separator, lineWidth: 1 / max(displayScale, 1)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("agent.context.\(chip.label)")
    }
}
