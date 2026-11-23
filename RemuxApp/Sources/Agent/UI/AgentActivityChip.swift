import SwiftUI

/// An action the agent runs somewhere the terminal isn't showing: another window, session or server. The
/// terminal says what and where in a chip instead of outlining anything, and a tap on it goes there.
struct AgentOffscreenActivity: Equatable {
    /// The highlight id of the action (`AgentHighlight.actionID`).
    let id: String
    /// What the chip says, for example "Agent is reading pane %4 in 3:logs".
    let text: String
    let server: String?
    let session: String
    /// The window the action acts in, by id (`@2`).
    let window: String?
    /// The pane the action acts on (`%4`).
    let pane: String?

    /// `action`, seen from the terminal `shown` on screen, whose windows name the action's window when it
    /// is in the same session.
    init(action: AgentAction, shown: AgentTerminalState) {
        let target = action.target
        id = AgentHighlight.actionID(action.id)
        server = target.server
        session = target.session
        window = target.window
        pane = target.pane
        text = Self.text(verb: action.verb, target: target, shown: shown)
    }

    static func text(verb: String, target: AgentActionTarget, shown: AgentTerminalState) -> String {
        let isShownSession = target.server == shown.server && target.session == shown.session
        // A window of the session on screen is named as tmux's status line does, `3:logs`.
        let windowName = target.window.map { id in
            guard isShownSession, let window = shown.windows.first(where: { $0.id == id }) else { return id }
            return window.index.map { "\($0):\(window.name)" } ?? window.name
        }
        let onServer = target.server.flatMap { $0 != shown.server ? " on \($0)" : nil } ?? ""
        let elsewhere = isShownSession ? "" : " in session \(target.session)\(onServer)"
        if verb == "ending session" { return "Agent is ending session \(target.session)\(onServer)" }
        let subject = if verb.hasSuffix("ing") {
            "Agent is \(verb)"
        } else if verb == "new window" {
            "Agent opened a new window"
        } else {
            "Agent \(verb)"
        }
        // The agent reads or closes a pane, but types or runs in one.
        let into = verb == "typing" || verb == "running" ? " in" : ""
        if let pane = target.pane {
            let window = isShownSession ? windowName.map { " in \($0)" } ?? "" : ""
            return "\(subject)\(into) pane \(pane)\(window)\(elsewhere)"
        }
        if let windowName {
            return "\(subject)\(into) window \(windowName)\(elsewhere)"
        }
        return subject + elsewhere
    }
}

/// The chip pinned under the top of the terminal while the agent acts out of sight. Tapping it shows where.
struct AgentActivityChip: View {
    let activity: AgentOffscreenActivity
    let onJump: () -> Void

    var body: some View {
        Button(action: onJump) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .imageScale(.small)
                    .accessibilityHidden(true)
                Text(activity.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .font(RemuxFont.font(.caption, weight: .medium))
            .foregroundStyle(RemuxAccent.onFill)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule(style: .continuous).fill(RemuxAccent.fill))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityLabel(Text(activity.text))
        .accessibilityHint(Text("Shows it"))
        .accessibilityIdentifier("agent.activity-chip")
    }
}

private struct AgentActivityJumpKey: EnvironmentKey {
    static let defaultValue: (@MainActor (AgentOffscreenActivity) -> Void)? = nil
}

private struct AgentOffscreenActivityKey: EnvironmentKey {
    static let defaultValue: AgentOffscreenActivity? = nil
}

private struct AgentShownWindowKeyKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The action the agent runs out of sight of the terminal on screen (`AgentHighlightModel.offscreenActivity`).
    var agentOffscreenActivity: AgentOffscreenActivity? {
        get { self[AgentOffscreenActivityKey.self] }
        set { self[AgentOffscreenActivityKey.self] = newValue }
    }

    /// Shows where an off-screen action runs: its session and window, focused.
    var agentActivityJump: (@MainActor (AgentOffscreenActivity) -> Void)? {
        get { self[AgentActivityJumpKey.self] }
        set { self[AgentActivityJumpKey.self] = newValue }
    }

    /// The key of the tab of the window on screen (`AgentHighlightModel.shownWindowKey`).
    var agentShownWindowKey: String? {
        get { self[AgentShownWindowKeyKey.self] }
        set { self[AgentShownWindowKeyKey.self] = newValue }
    }
}
