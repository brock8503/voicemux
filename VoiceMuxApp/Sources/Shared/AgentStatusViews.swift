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

/// The orb alone, for when every agent is idle, read by VoiceOver as "All agents idle".
struct AgentStatusIdleOrb: View {
    let orb: AgentOrbColors
    let isCurrent: Bool
    var diameter: CGFloat = 20

    var body: some View {
        AgentOrbStatic(colors: orb, diameter: diameter)
            .opacity(AgentStatusDimming.text(isCurrent))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AgentStatusViews.accessibilityLabel(.zero))
    }
}

/// The compact island's leading side: the working count, or the orb when every agent is idle.
struct AgentStatusCompactLeading: View {
    let state: AgentStatusAttributes.ContentState
    let orb: AgentOrbColors

    var body: some View {
        if state.counts.allIdle {
            AgentStatusIdleOrb(orb: orb, isCurrent: state.isCurrent)
        } else {
            AgentStatusDotCount(state: .working, count: state.counts.working, isCurrent: state.isCurrent)
        }
    }
}

/// The compact island's trailing side: the waiting count, or nothing when every agent is idle.
struct AgentStatusCompactTrailing: View {
    let state: AgentStatusAttributes.ContentState

    var body: some View {
        if !state.counts.allIdle {
            AgentStatusDotCount(state: .needsAttention, count: state.counts.waiting, isCurrent: state.isCurrent)
        }
    }
}

/// The minimal island, beside another app's activity: one count, as `AgentStatusViews.minimal` picks it, or the
/// orb when every agent is idle.
struct AgentStatusMinimal: View {
    let state: AgentStatusAttributes.ContentState
    let orb: AgentOrbColors

    var body: some View {
        if state.counts.allIdle {
            AgentStatusIdleOrb(orb: orb, isCurrent: state.isCurrent)
        } else {
            let shown = AgentStatusViews.minimal(state.counts)
            AgentStatusDotCount(state: shown.state, count: shown.count, isCurrent: state.isCurrent, dotSize: 6)
        }
    }
}

/// Both counts with their words: "● 3 working   ● 1 waiting", as the expanded island and the lock screen show them.
struct AgentStatusCountsRow: View {
    let state: AgentStatusAttributes.ContentState
    /// One count above the other, for a line too narrow for both.
    var stacked = false

    var body: some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 16))
        layout {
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
                .lineLimit(1)
            Text(word)
                .font(.subheadline)
                .lineLimit(1)
        }
        .opacity(AgentStatusDimming.text(state.isCurrent))
    }
}

/// The expanded island's counts, across its bottom: on one row, or one above the other where the row would be cut.
struct AgentStatusExpandedCounts: View {
    let state: AgentStatusAttributes.ContentState

    var body: some View {
        ViewThatFits(in: .horizontal) {
            AgentStatusCountsRow(state: state)
            AgentStatusCountsRow(state: state, stacked: true)
        }
    }
}

/// The lock screen's banner: the orb, "VoiceMux", then both counts. Phones without an island show it too. Where
/// the line can't hold it all, at the larger text sizes or with two-digit counts, "VoiceMux" goes first, then the orb,
/// and then the counts stack on two lines beside the orb. The words are never dropped, as the dots' colours alone
/// would have to say which is which, and no word breaks.
struct AgentStatusLockScreenView: View {
    let state: AgentStatusAttributes.ContentState
    let orb: AgentOrbColors

    var body: some View {
        Group {
            if state.counts.allIdle {
                idleLine
            } else {
                countsLines
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // The banner's tint is dark in either appearance; iOS 18 would draw primary text black in light mode.
        .foregroundStyle(.white)
    }

    /// Every agent idle: the orb and "VoiceMux", and no counts.
    private var idleLine: some View {
        HStack(spacing: 10) {
            orbView
            Text(verbatim: "VoiceMux")
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .opacity(AgentStatusDimming.text(state.isCurrent))
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("VoiceMux, \(AgentStatusViews.accessibilityLabel(.zero))")
    }

    private var countsLines: some View {
        ViewThatFits(in: .horizontal) {
            line(title: true, orb: true)
            line(title: false, orb: true)
            line(title: false, orb: false)
            HStack(spacing: 10) {
                orbView
                AgentStatusCountsRow(state: state, stacked: true)
                Spacer(minLength: 0)
            }
        }
    }

    private var orbView: some View {
        AgentOrbStatic(colors: orb, diameter: 28)
            .opacity(AgentStatusDimming.text(state.isCurrent))
            .accessibilityHidden(true)
    }

    private func line(title: Bool, orb showsOrb: Bool) -> some View {
        HStack(spacing: 10) {
            if showsOrb { orbView }
            if title {
                Text(verbatim: "VoiceMux")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .opacity(AgentStatusDimming.text(state.isCurrent))
            }
            Spacer(minLength: 8)
            AgentStatusCountsRow(state: state)
        }
    }
}

enum AgentStatusViews {
    /// What VoiceOver reads for the counts: "3 agents working, 1 waiting", or "All agents idle".
    static func accessibilityLabel(_ counts: AgentStatusCounts) -> String {
        if counts.allIdle { return "All agents idle" }
        let working = counts.working == 1 ? "1 agent working" : "\(counts.working) agents working"
        return "\(working), \(counts.waiting) waiting"
    }

    /// The minimal island's one count: the waiting ones if any wait, else the working ones.
    static func minimal(_ counts: AgentStatusCounts) -> (state: TerminalPaneAgentState, count: Int) {
        counts.waiting > 0 ? (.needsAttention, counts.waiting) : (.working, counts.working)
    }
}
