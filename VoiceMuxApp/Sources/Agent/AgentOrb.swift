import SwiftUI
import UIKit

/// The agent's presence: the app icon's voice pane, a disc of the accent with three bars that rise with the audio level; it swells with the audio level, and pulses once each time `pulseKey`
/// changes to a new value (as a tool call begins). Reduce Motion drops the scale and lets the opacity carry the
/// level, and the pulse, instead.
struct AgentOrb: View {
    let level: Float
    let activity: AgentActivity
    let diameter: CGFloat
    let pulseKey: PulseKey?
    /// Recent levels, oldest first (`AgentAudioLevel.history`): an orb at least `waveDiameter` across moves each of
    /// its bars with a different one.
    let history: [Float]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.voicemuxAppTheme) private var theme
    @State private var isPulsing = false

    init(level: Float, activity: AgentActivity, diameter: CGFloat, pulseKey: PulseKey? = nil, history: [Float] = []) {
        self.history = history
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

    /// The orb's fill, top to bottom: a light tint of the theme's accent, then the accent, as on the app icon.
    static func gradientStops(theme: TerminalTheme?) -> [UIColor] {
        let accent = AgentAccent.uiColor(.fill, theme: theme)
        return [accent.voicemuxBlended(with: .white, fraction: 0.25), accent]
    }

    /// The voice bars' ink: the terminal's background, so the orb reads as the icon's wave pane.
    static func barInk(theme: TerminalTheme?) -> UIColor {
        UIColor(voicemuxHex: (theme ?? TerminalSettings.default.theme).terminalBackgroundHex)
    }

    /// The three voice bars' heights, as fractions of the orb's diameter: short, tall, middle, as on the icon,
    /// growing from a resting height toward full as `level` rises.
    static func barHeights(level: Double) -> [CGFloat] {
        let level = CGFloat(min(max(level, 0), 1))
        return [0.21, 0.46, 0.29].map { $0 * (0.7 + 0.5 * level) }
    }

    /// Thinking reads quieter than listening or speaking.
    private var baseOpacity: Double { activity == .thinking ? 0.8 : 1 }

    @State private var isBreathing = false

    /// The breathing never ends, so it stops under Reduce Motion and under UI tests (`AgentUITestMotion`).
    private var breathingStill: Bool { reduceMotion || AgentUITestMotion.holdsStill }

    var body: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: Self.gradientStops(theme: theme).map { Color(uiColor: $0) },
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay { bars }
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.3), radius: diameter * 0.05, y: diameter * 0.03)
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

    /// The smallest orb whose bars follow `history`; smaller ones move all three bars with the current level.
    static let waveDiameter: CGFloat = 80

    /// Whether an orb this wide, with this much history, moves its bars independently.
    static func drawsWave(diameter: CGFloat, history: [Float]) -> Bool {
        diameter >= waveDiameter && history.count >= 3
    }

    /// How many history steps back each bar reads: the tall middle bar the newest level, its neighbours older ones,
    /// so the three rise and fall out of step like a voice.
    static let waveLags = [2, 0, 1]

    /// The three bars' heights, as fractions of the diameter: the icon's short, tall, middle shape, each scaled by
    /// the level `waveLags` steps back in `history`.
    static func waveHeights(history: [Float]) -> [CGFloat] {
        zip([0.21, 0.46, 0.29] as [CGFloat], waveLags).map { base, lag in
            let index = max(history.count - 1 - lag, 0)
            let level = history.isEmpty ? 0 : CGFloat(min(max(history[index], 0), 1))
            return base * (0.5 + 0.9 * level)
        }
    }

    private var bars: some View {
        let wave = Self.drawsWave(diameter: diameter, history: history)
        let heights = wave ? Self.waveHeights(history: history) : Self.barHeights(level: clampedLevel)
        return HStack(spacing: diameter * 0.067) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, height in
                Capsule()
                    .fill(Color(uiColor: Self.barInk(theme: theme)))
                    .frame(width: diameter * 0.1, height: diameter * height)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: heights)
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
        AgentOrb(
            level: meter.level, activity: activity, diameter: diameter, pulseKey: pulseKey,
            history: diameter >= AgentOrb.waveDiameter ? meter.history : []
        )
    }
}
