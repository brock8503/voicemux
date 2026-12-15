import ActivityKit
import SwiftUI

// The agent status the app and its Live Activity extension both draw. This file builds in both targets, so it
// depends on nothing but the system frameworks.

/// A coding agent's state in a pane, as `tmux-agent-status` records it in `@agent_active`.
enum TerminalPaneAgentState: Equatable, Sendable {
    case idle, working, needsAttention

    /// "0", "1" or "2"; anything else is no agent.
    init?(tmuxValue: some StringProtocol) {
        switch tmuxValue {
        case "0": self = .idle
        case "1": self = .working
        case "2": self = .needsAttention
        default: return nil
        }
    }

    /// Lower is more urgent: an agent that needs the user, then one at work, then one waiting.
    var urgency: Int {
        switch self {
        case .needsAttention: 0
        case .working: 1
        case .idle: 2
        }
    }

    /// The state's dot, in the colours of the tmux window navigator (prefix+w). The navigation menu and the
    /// Dynamic Island both read it here, so they always agree.
    var color: Color {
        switch self {
        case .idle: Color.gray
        case .working: Color.green
        case .needsAttention: Color.orange
        }
    }
}

/// How many agents are at work and how many are waiting for a response. Idle agents aren't counted.
struct AgentStatusCounts: Codable, Hashable, Sendable {
    static let zero = AgentStatusCounts(working: 0, waiting: 0)

    var working: Int
    var waiting: Int

    init(working: Int, waiting: Int) {
        self.working = working
        self.waiting = waiting
    }

    /// No agent works or waits: the island then shows only the orb.
    var allIdle: Bool { working == 0 && waiting == 0 }

    init(states: some Sequence<TerminalPaneAgentState>) {
        var counts = Self.zero
        for state in states {
            switch state {
            case .working: counts.working += 1
            case .needsAttention: counts.waiting += 1
            case .idle: break
            }
        }
        self = counts
    }
}

/// The orb's colours: the top and bottom of its disc and its bars' ink, as RGB hex. The app sends its theme's
/// with the activity, so the lock screen's orb is the one in the app.
struct AgentOrbColors: Codable, Hashable, Sendable {
    var top: UInt32
    var bottom: UInt32
    var ink: UInt32
}

/// The agent status Live Activity. Only the orb's colours stay for its life; the counts change.
struct AgentStatusAttributes: ActivityAttributes {
    var orb: AgentOrbColors

    struct ContentState: Codable, Hashable, Sendable {
        var counts: AgentStatusCounts
        /// False once the app can't keep the counts current: the island then dims them in place.
        var isCurrent: Bool
    }
}
