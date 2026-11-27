import SwiftUI

/// An action the agent runs somewhere the terminal isn't showing: another window, session or server. The
/// terminal says what and where in a chip instead of outlining anything, and a tap on it goes there when
/// `canJump`.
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
    /// Whether a tap goes there: only when the action names its server (one run from Home doesn't, and a
    /// session of the same name on another server is someone else's), and never to what the action is
    /// ending or closing.
    let canJump: Bool

    /// Tools whose target is going away, so there is nothing to go to.
    static let endingTools: Set<String> = ["kill_session", "close_window", "close_pane"]

    /// `action`, seen from the terminal `shown` on screen, whose windows name the action's window when it
    /// is in the same session.
    init(action: AgentAction, shown: AgentTerminalState) {
        let target = action.target
        id = AgentHighlight.actionID(action.id)
        server = target.server
        session = target.session
        window = target.window
        pane = target.pane
        canJump = target.server != nil && !Self.endingTools.contains(action.tool)
        text = Self.text(verb: action.verb, target: target, shown: shown)
    }

    @MainActor private static var jumpInFlight = false

    /// Goes where `activity` acts, through `control`: its session, opened on its own server if it isn't the
    /// one on screen, then its pane or window focused. Does nothing when it can't jump; what can't be
    /// reached is left as it is.
    @MainActor static func show(_ activity: AgentOffscreenActivity, control: any VoiceMuxAppControlling) async {
        guard activity.canJump, let server = activity.server, !jumpInFlight else { return }
        // One jump at a time: a tap while one is connecting is ignored, so two never race the session switch.
        jumpInFlight = true
        defer { jumpInFlight = false }
        let shown: AgentTerminalState? = if case .terminal(let state) = control.screen { state } else { nil }
        if shown?.server != server || shown?.session != activity.session {
            guard (try? await control.openSession(server: server, session: activity.session)) == true else { return }
        }
        if let pane = activity.pane {
            try? control.focusPane(pane)
        } else if let window = activity.window {
            try? control.focusWindow(window)
        }
    }

    static func text(verb: String, target: AgentActionTarget, shown: AgentTerminalState) -> String {
        let isShownSession = target.server == shown.server && target.session == shown.session
        let windowName = Self.windowName(target, shown: isShownSession ? shown : nil)
        let onServer = target.server.flatMap { $0 != shown.server ? " on \($0)" : nil } ?? ""
        // A window known only by its tmux id isn't named, so the session says where instead.
        let elsewhere = isShownSession && (windowName != nil || target.pane != nil || target.window == nil)
            ? "" : " in session \(target.session)\(onServer)"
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

    /// The window as tmux's status line names it, `3:logs`: from the windows of `shown` (the session on screen)
    /// when it lists it, else from what the action knew of it. Nil without a window or a name for it: the raw
    /// tmux id (`@9`) is never shown.
    private static func windowName(_ target: AgentActionTarget, shown: AgentTerminalState?) -> String? {
        guard let id = target.window else { return nil }
        if let window = shown?.windows.first(where: { $0.id == id }) {
            return window.index.map { "\($0):\(window.name)" } ?? window.name
        }
        let name = target.windowName.flatMap { $0.isEmpty ? nil : $0 }
        switch (target.windowIndex, name) {
        case (let index?, let name?): return "\(index):\(name)"
        case (let index?, nil): return "\(index)"
        case (nil, let name?): return name
        case (nil, nil): return nil
        }
    }
}

/// The chip that names what the agent does out of sight: in the dock in place of its caption line, or in the
/// drawer under its header, never over the terminal, which keeps its size. Tapping it shows where, when there is
/// somewhere to go.
struct AgentActivityChip: View {
    let activity: AgentOffscreenActivity
    /// The dock's size: one caption line tall, so the bar keeps its height.
    var compact = false
    let onJump: () -> Void

    var body: some View {
        if activity.canJump {
            Button(action: onJump) { label }
                .buttonStyle(.plain)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityLabel(Text(activity.text))
                .accessibilityHint(Text("Shows it"))
                .accessibilityIdentifier("agent.activity-chip")
        } else {
            // Nowhere to go: it only says what the agent does.
            label
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityElement()
                .accessibilityLabel(Text(activity.text))
                .accessibilityIdentifier("agent.activity-chip")
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(activity.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if activity.canJump {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
        }
        .font(VoiceMuxFont.font(compact ? .caption2 : .caption, weight: .medium))
        .foregroundStyle(AgentAccent.onFill)
        .padding(.horizontal, compact ? 6 : 12)
        .padding(.vertical, compact ? 1 : 6)
        .fixedSize(horizontal: false, vertical: true)
        .background(Capsule(style: .continuous).fill(AgentAccent.fill))
        .contentShape(Capsule(style: .continuous))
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
