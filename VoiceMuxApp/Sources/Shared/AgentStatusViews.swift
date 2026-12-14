import SwiftUI

// The agent status Live Activity's views. The widget extension shows them; they live here, beside the model, so
// the app's tests can render them too. Like `AgentStatus.swift`, this file depends only on the system frameworks.

extension Color {
    init(agentStatusHex hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// The agent's orb at rest: a disc in the accent with three still bars, the app icon's voice pane. `AgentOrb`
/// draws this when it holds still, and the lock screen shows it as VoiceMux's icon.
struct AgentOrbStatic: View {
    /// The icon's bar shape, short, tall, middle, as fractions of the diameter.
    static let barShape: [CGFloat] = [0.21, 0.46, 0.29]
    /// The bars' heights at rest, as fractions of the diameter: the bottom of the waiting breath.
    static let restingHeights = barShape.map { $0 * 0.62 }

    let top: Color
    let bottom: Color
    let ink: Color
    let diameter: CGFloat

    init(top: Color, bottom: Color, ink: Color, diameter: CGFloat) {
        self.top = top
        self.bottom = bottom
        self.ink = ink
        self.diameter = diameter
    }

    /// The orb in the colours the app sent with the activity.
    init(colors: AgentOrbColors, diameter: CGFloat) {
        self.init(
            top: Color(agentStatusHex: colors.top),
            bottom: Color(agentStatusHex: colors.bottom),
            ink: Color(agentStatusHex: colors.ink),
            diameter: diameter
        )
    }

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                HStack(spacing: diameter * 0.067) {
                    ForEach(Array(Self.restingHeights.enumerated()), id: \.offset) { _, height in
                        Capsule()
                            .fill(ink)
                            .frame(width: diameter * 0.1, height: diameter * height)
                    }
                }
            }
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.3), radius: diameter * 0.05, y: diameter * 0.03)
    }
}

/// How the island dims counts it can't keep current: in place, with the layout unchanged.
enum AgentStatusDimming {
    static let dot = 0.35
    static let text = 0.4

    static func dot(_ isCurrent: Bool) -> Double { isCurrent ? 1 : dot }
    static func text(_ isCurrent: Bool) -> Double { isCurrent ? 1 : text }
}

/// A state's dot and its count, as the compact and minimal island show them: "● 3".
struct AgentStatusDotCount: View {
    let state: TerminalPaneAgentState
    let count: Int
    let isCurrent: Bool
    var dotSize: CGFloat = 8

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(state.color)
                .frame(width: dotSize, height: dotSize)
                .opacity(AgentStatusDimming.dot(isCurrent))
            Text(count, format: .number)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .opacity(AgentStatusDimming.text(isCurrent))
        }
    }
}

/// Both counts with their words: "● 3 working   ● 1 waiting", as the expanded island and the lock screen show them.
struct AgentStatusCountsRow: View {
    let state: AgentStatusAttributes.ContentState

    var body: some View {
        HStack(spacing: 16) {
            item(.working, state.counts.working, "working")
            item(.needsAttention, state.counts.waiting, "waiting")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AgentStatusViews.accessibilityLabel(state.counts))
    }

    private func item(_ dot: TerminalPaneAgentState, _ count: Int, _ word: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dot.color)
                .frame(width: 10, height: 10)
                .opacity(AgentStatusDimming.dot(state.isCurrent))
            Text(count, format: .number)
                .font(.system(.title3, design: .rounded, weight: .bold))
                .monospacedDigit()
            Text(word)
                .font(.subheadline)
        }
        .opacity(AgentStatusDimming.text(state.isCurrent))
    }
}

/// The lock screen's banner: the orb, "VoiceMux", then both counts. Phones without an island show it too.
struct AgentStatusLockScreenView: View {
    let state: AgentStatusAttributes.ContentState
    let orb: AgentOrbColors

    var body: some View {
        HStack(spacing: 10) {
            AgentOrbStatic(colors: orb, diameter: 28)
                .opacity(AgentStatusDimming.text(state.isCurrent))
                .accessibilityHidden(true)
            Text(verbatim: "VoiceMux")
                .font(.subheadline.weight(.medium))
                .opacity(AgentStatusDimming.text(state.isCurrent))
            Spacer(minLength: 8)
            AgentStatusCountsRow(state: state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // The banner's tint is dark in either appearance; iOS 18 would draw primary text black in light mode.
        .foregroundStyle(.white)
    }
}

enum AgentStatusViews {
    /// What VoiceOver reads for the counts: "3 agents working, 1 waiting".
    static func accessibilityLabel(_ counts: AgentStatusCounts) -> String {
        let working = counts.working == 1 ? "1 agent working" : "\(counts.working) agents working"
        return "\(working), \(counts.waiting) waiting"
    }

    /// The minimal island's one count: the waiting ones if any wait, else the working ones.
    static func minimal(_ counts: AgentStatusCounts) -> (state: TerminalPaneAgentState, count: Int) {
        counts.waiting > 0 ? (.needsAttention, counts.waiting) : (.working, counts.working)
    }
}
