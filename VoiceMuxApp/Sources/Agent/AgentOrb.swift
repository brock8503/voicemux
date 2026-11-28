import SwiftUI
import UIKit

/// The agent's presence: a soft orb that swells with the audio level, and pulses once each time `pulseKey`
/// changes to a new value (as a tool call begins). Reduce Motion drops the scale and lets the opacity carry the
/// level, and the pulse, instead.
struct AgentOrb: View {
    let level: Float
    let activity: AgentActivity
    let diameter: CGFloat
    let pulseKey: PulseKey?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.voicemuxAppTheme) private var theme
    @State private var isPulsing = false

    init(level: Float, activity: AgentActivity, diameter: CGFloat, pulseKey: PulseKey? = nil) {
        self.level = level
        self.activity = activity
        self.diameter = diameter
        self.pulseKey = pulseKey
    }

    /// Which tool call began last: one run of a call id.
    struct PulseKey: Hashable {
        let id: String
        let startedAt: ContinuousClock.Instant
    }

    /// The key of the call that began last among `actions` (`AgentActivityTracker.actions`), which list calls
    /// in the order they began, nil when none has.
    static func pulseKey(_ actions: [AgentAction]) -> PulseKey? {
        actions.last.map { PulseKey(id: $0.id, startedAt: $0.startedAt) }
    }

    /// How the pulse changes the orb at its peak.
    struct Pulse: Equatable {
        let scale: CGFloat
        let opacity: Double
    }

    /// The orb's scale and opacity factors while `pulsing`: a swell, or under Reduce Motion a dip in opacity.
    static func pulse(pulsing: Bool, reduceMotion: Bool) -> Pulse {
        guard pulsing else { return Pulse(scale: 1, opacity: 1) }
        return reduceMotion ? Pulse(scale: 1, opacity: 0.5) : Pulse(scale: 1.12, opacity: 1)
    }

    private var clampedLevel: Double { Double(min(max(level, 0), 1)) }

    /// The orb's gradient stops, from the light highlight to the deep rim: the theme's pink, then its accent.
    static func gradientStops(theme: TerminalTheme?) -> [UIColor] {
        let accent = AgentAccent.uiColor(.fill, theme: theme)
        let warm = theme?.paletteUIColor(AgentAccent.warmPaletteIndex) ?? accent
        return [
            warm.voicemuxBlended(with: .white, fraction: 0.7),
            warm,
            accent,
            accent.voicemuxBlended(with: .black, fraction: 0.45),
        ]
    }

    /// Thinking reads quieter than listening or speaking.
    private var baseOpacity: Double { activity == .thinking ? 0.8 : 1 }

    @State private var isBreathing = false

    /// The breathing never ends, so it stops under Reduce Motion and under UI tests (`AgentUITestMotion`).
    private var breathingStill: Bool { reduceMotion || AgentUITestMotion.holdsStill }

    var body: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: Self.gradientStops(theme: theme).map { Color(uiColor: $0) },
                    center: UnitPoint(x: 0.35, y: 0.3),
                    startRadius: 0,
                    endRadius: diameter * 0.75
                )
            )
            .frame(width: diameter, height: diameter)
            .shadow(color: AgentAccent.color(.fill, theme: theme).opacity(0.55), radius: max(diameter * 0.18, 4))
            .scaleEffect(breathingStill || !isBreathing ? 1 : 1.04)
            .animation(
                breathingStill ? nil : .easeInOut(duration: 1.8).repeatForever(autoreverses: true),
                value: isBreathing
            )
            .scaleEffect(reduceMotion ? 1 : 1 + clampedLevel * 0.08)
            .opacity(reduceMotion ? baseOpacity * (0.65 + clampedLevel * 0.35) : baseOpacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: clampedLevel)
            .scaleEffect(pulse.scale)
            .opacity(pulse.opacity)
            .onAppear { isBreathing = true }
            .onChange(of: pulseKey) { _, key in
                guard key != nil else { return }
                withAnimation(.easeOut(duration: 0.15)) { isPulsing = true } completion: {
                    withAnimation(.easeIn(duration: 0.3)) { isPulsing = false }
                }
            }
            .accessibilityHidden(true)
    }

    private var pulse: Pulse { Self.pulse(pulsing: isPulsing, reduceMotion: reduceMotion) }
}

/// An `AgentOrb` that follows the session's meter by itself, so the view around it isn't redrawn on each tick.
struct AgentMeteredOrb: View {
    @ObservedObject var meter: AgentAudioLevel
    let activity: AgentActivity
    let diameter: CGFloat
    var pulseKey: AgentOrb.PulseKey?

    var body: some View {
        AgentOrb(level: meter.level, activity: activity, diameter: diameter, pulseKey: pulseKey)
    }
}
