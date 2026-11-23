import SwiftUI

/// The agent's presence: a soft orb that swells with the audio level. Reduce Motion drops the scale and lets
/// the opacity carry the level instead.
struct AgentOrb: View {
    let level: Float
    let activity: AgentActivity
    let diameter: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.remuxAppTheme) private var theme

    init(level: Float, activity: AgentActivity, diameter: CGFloat) {
        self.level = level
        self.activity = activity
        self.diameter = diameter
    }

    private var clampedLevel: Double { Double(min(max(level, 0), 1)) }

    private var foreground: Color {
        guard let theme else { return .primary }
        return Color(
            red: Double((theme.terminalForegroundHex >> 16) & 0xFF) / 255,
            green: Double((theme.terminalForegroundHex >> 8) & 0xFF) / 255,
            blue: Double(theme.terminalForegroundHex & 0xFF) / 255
        )
    }

    /// Thinking reads quieter than listening or speaking.
    private var baseOpacity: Double { activity == .thinking ? 0.8 : 1 }

    var body: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [RemuxAccent.fill, foreground.opacity(0.55)],
                    center: .center,
                    startRadius: 0,
                    endRadius: diameter / 2
                )
            )
            .frame(width: diameter, height: diameter)
            .scaleEffect(reduceMotion ? 1 : 1 + clampedLevel * 0.08)
            .opacity(reduceMotion ? baseOpacity * (0.65 + clampedLevel * 0.35) : baseOpacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: clampedLevel)
            .accessibilityHidden(true)
    }
}

/// An `AgentOrb` that follows the session's meter by itself, so the view around it isn't redrawn on each tick.
struct AgentMeteredOrb: View {
    @ObservedObject var meter: AgentAudioLevel
    let activity: AgentActivity
    let diameter: CGFloat

    var body: some View {
        AgentOrb(level: meter.level, activity: activity, diameter: diameter)
    }
}
