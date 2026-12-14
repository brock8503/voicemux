import SwiftUI
import UIKit

/// The agent's presence: the app icon's voice pane, a disc of the accent with three bars that jump like an EQ with the audio and breathe while it waits; it swells with the audio level, and pulses once each time `pulseKey`
/// changes to a new value (as a tool call begins). Reduce Motion drops the scale and lets the opacity carry the
/// level, and the pulse, instead.
/// The orb as a button, the same wherever it is: the terminal's toolbar, Home's bar, the agent's bar and the
/// drawer's top right. Its size is fixed, like the toolbar keys beside it, at every text size.
enum AgentOrbButtonMetrics {
    /// The orb's drawn diameter: one of the accent circles, the composer's send button's size.
    static func diameter(isCompact: Bool) -> CGFloat { AccentCircleMetrics.diameter(isCompact: isCompact) }
    /// The button's tap target: the toolbar orb's, its 38-point key with the group's touch padding around it.
    static let target = CGSize(width: 44, height: GhosttyKeyboardChromeSizing.baselineHeight)
}

struct AgentOrb: View {
    let level: Float
    let activity: AgentActivity
    let diameter: CGFloat
    let pulseKey: PulseKey?
    /// Recent levels, oldest first (`AgentAudioLevel.history`): each bar follows a different one.
    let history: [Float]
    /// Holds the bars still, with no breathing, as on a button that only stands for the agent.
    let isStill: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.voicemuxAppTheme) private var theme
    @State private var isPulsing = false

    init(level: Float, activity: AgentActivity, diameter: CGFloat, pulseKey: PulseKey? = nil, history: [Float] = [], isStill: Bool = false) {
        self.history = history
        self.isStill = isStill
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

    /// The orb's colours as the agent status Live Activity takes them: the same stops and ink, as RGB hex.
    static func colors(theme: TerminalTheme?) -> AgentOrbColors {
        let stops = gradientStops(theme: theme)
        return AgentOrbColors(top: hex(stops[0]), bottom: hex(stops[1]), ink: hex(barInk(theme: theme)))
    }

    private static func hex(_ color: UIColor) -> UInt32 {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let byte = { (value: CGFloat) in UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    /// Thinking reads quieter than listening or speaking.
    private var baseOpacity: Double { activity == .thinking ? 0.8 : 1 }

    /// The breathing never ends, so it stops under Reduce Motion and under UI tests (`AgentUITestMotion`).
    private var breathingStill: Bool { isStill || reduceMotion || AgentUITestMotion.holdsStill }

    /// Whether the orb is drawn as `AgentOrbStatic`, the still orb the lock screen shows too: on a button that holds
    /// still with no audio. Reduce Motion and UI tests hold the bars still through the timeline instead.
    var drawsStatic: Bool { isStill && level == 0 }

    var body: some View {
        disc
            .scaleEffect(reduceMotion ? 1 : 1 + clampedLevel * 0.08)
            .opacity(reduceMotion ? baseOpacity * (0.65 + clampedLevel * 0.35) : baseOpacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: clampedLevel)
            .scaleEffect(pulse.scale)
            .opacity(pulse.opacity)
            .onChange(of: pulseKey) { _, key in
                guard key != nil else { return }
                withAnimation(.easeOut(duration: 0.15)) { isPulsing = true } completion: {
                    withAnimation(.easeIn(duration: 0.3)) { isPulsing = false }
                }
            }
            .accessibilityHidden(true)
    }

    /// The icon's bar shape, short, tall, middle, as fractions of the diameter.
    static let barShape = AgentOrbStatic.barShape

    /// How many history steps back each bar reads, and how hard it responds: the tall middle bar the newest level,
    /// its neighbours older ones with more gain, so the three jump apart like an EQ.
    static let eqLags = [2, 0, 1]
    static let eqGains: [CGFloat] = [1.35, 1, 1.2]

    /// One breath of the waiting bars, in seconds, and how far apart in phase they rise.
    static let breathPeriod: Double = 1.8
    static let breathStagger: Double = 0.8

    /// The bars' heights, as fractions of the diameter, at `time` seconds. While audio flows each bar follows its
    /// lagged level in `history` (or `level`, without history); as it falls silent they ease into a slow breath
    /// that ripples across them. `breathes` false holds the waiting bars still.
    static func barHeights(level: Double, history: [Float], time: Double, breathes: Bool = true) -> [CGFloat] {
        let current = CGFloat(min(max(level, 0), 1))
        // How much audio is flowing: full from a level of about 0.12 up.
        let flow = min(current / 0.12, 1)
        return barShape.indices.map { index in
            let lag = eqLags[index]
            let sample = history.isEmpty ? current : CGFloat(min(max(history[max(history.count - 1 - lag, 0)], 0), 1))
            let eq = barShape[index] * min(0.45 + 1.0 * sample * eqGains[index], 1.4)
            let phase = breathes ? (time / breathPeriod - Double(index) * breathStagger / Double.pi) * 2 * Double.pi : -Double.pi / 2
            let breath = barShape[index] * (0.62 + 0.22 * CGFloat(0.5 + 0.5 * sin(phase)))
            return breath + (eq - breath) * flow
        }
    }

    @ViewBuilder private var disc: some View {
        let stops = Self.gradientStops(theme: theme).map { Color(uiColor: $0) }
        if drawsStatic {
            AgentOrbStatic(
                top: stops[0], bottom: stops[1], ink: Color(uiColor: Self.barInk(theme: theme)), diameter: diameter
            )
        } else {
            Circle()
                .fill(LinearGradient(colors: stops, startPoint: .top, endPoint: .bottom))
                .overlay { bars }
                .frame(width: diameter, height: diameter)
                .shadow(color: .black.opacity(0.3), radius: diameter * 0.05, y: diameter * 0.03)
        }
    }

    private var bars: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: breathingStill)) { context in
            let heights = Self.barHeights(
                level: clampedLevel, history: history,
                time: context.date.timeIntervalSinceReferenceDate, breathes: !breathingStill
            )
            HStack(spacing: diameter * 0.067) {
                ForEach(Array(heights.enumerated()), id: \.offset) { _, height in
                    Capsule()
                        .fill(Color(uiColor: Self.barInk(theme: theme)))
                        .frame(width: diameter * 0.1, height: diameter * height)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.06), value: heights)
        }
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
            history: meter.history
        )
    }
}
