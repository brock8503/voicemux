import SwiftUI

/// A window's agents, as its row in the navigation menu shows them after its pane count: a dot for each pane
/// running an agent, most urgent first, at most `cap`, and how many more past those.
struct TerminalNavigationAgentDots: Equatable {
    static let cap = 4

    let shown: [TerminalPaneAgentState]
    let more: Int
    private let ordered: [TerminalPaneAgentState]

    /// Nil when no pane runs an agent: such a window has no dots.
    init?(_ states: [TerminalPaneAgentState]) {
        guard !states.isEmpty else { return nil }
        ordered = states.sorted { $0.urgency < $1.urgency }
        shown = Array(ordered.prefix(Self.cap))
        more = ordered.count - shown.count
    }

    /// How VoiceOver reads the dots: "1 agent needs attention, 2 working, 1 idle".
    var accessibilityText: String {
        let states: [TerminalPaneAgentState] = [.needsAttention, .working, .idle]
        let groups: [(TerminalPaneAgentState, Int)] = states.compactMap { state in
            let count = ordered.filter { $0 == state }.count
            return count > 0 ? (state, count) : nil
        }
        return groups.enumerated().map { index, group in
            let (state, count) = group
            let noun = index == 0 ? (count == 1 ? " agent" : " agents") : ""
            let words = switch state {
            case .needsAttention: count == 1 ? "needs attention" : "need attention"
            case .working: "working"
            case .idle: "idle"
            }
            return "\(count)\(noun) \(words)"
        }.joined(separator: ", ")
    }
}

/// A window's agent dots: the pane rows' indicator, 8 pt and 4 pt apart, then "+N" for any past the cap.
struct TerminalNavigationAgentDotsView: View {
    let dots: TerminalNavigationAgentDots

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(dots.shown.enumerated()), id: \.offset) { _, state in
                Circle().fill(state.color).frame(width: 8, height: 8)
            }
            if dots.more > 0 {
                Text("+\(dots.more)")
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityHidden(true)
    }
}
