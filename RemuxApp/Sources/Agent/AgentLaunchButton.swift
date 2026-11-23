import SwiftUI

/// Starts a text conversation with the agent; a long press starts voice mode instead. While one is live and out
/// of sight, a small dot says so.
struct AgentLaunchButton: View {
    @ObservedObject var agent: AgentSession
    var width: CGFloat = 38
    var height: CGFloat = 36
    /// Asked on each tap; the floating button says no to the tap that ends a drag.
    var shouldLaunch: @MainActor () -> Bool = { true }

    @Environment(\.agentStartVoice) private var startVoice

    /// How long a press is held before it starts voice mode.
    static let voicePressDuration: Double = 0.5

    private static let orbDiameter: CGFloat = 22

    // Gestures rather than a Button: a Button's action also fires on the release that ends a long press.
    var body: some View {
        AgentMeteredOrb(meter: agent.meter, activity: agent.activity, diameter: Self.orbDiameter)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(Self.tapOrHold(
                onTap: launchText,
                onHold: {
                    guard shouldLaunch() else { return }
                    startVoice?()
                }
            ))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Agent")
            .accessibilityValue(phaseValue)
            .accessibilityHint(startVoice == nil ? "" : "Touch and hold to talk hands-free.")
            .accessibilityAction { launchText() }
            .accessibilityActions {
                if let startVoice {
                    Button("Start voice conversation") { startVoice() }
                }
            }
            .accessibilityIdentifier("agent.launch")
            // Outside the button's element, so it can be found on its own; at the orb's top trailing edge.
            .overlay(alignment: .topTrailing) {
                if isLiveAndHidden {
                    Circle()
                        .fill(RemuxAccent.fill)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                        .frame(width: 8, height: 8)
                        .offset(x: 3 - (width - Self.orbDiameter) / 2, y: (height - Self.orbDiameter) / 2 - 3)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("agent.launch.live-dot")
                }
            }
    }

    /// A long press, or a tap when the press ends before it counts as long. The long press goes first: a tap
    /// tried first would take every press, since it has no time limit.
    static func tapOrHold(
        onTap: @escaping () -> Void,
        onHold: @escaping () -> Void
    ) -> some Gesture {
        LongPressGesture(minimumDuration: voicePressDuration)
            .onEnded { _ in onHold() }
            .exclusively(before: TapGesture().onEnded(onTap))
    }

    private func launchText() {
        guard shouldLaunch() else { return }
        Task { await agent.launch(mode: .text) }
    }

    private var isLiveAndHidden: Bool {
        agent.phase == .live && agent.presentation == .hidden
    }

    private var phaseValue: String {
        switch agent.phase {
        case .connecting: "Connecting"
        case .live: "Connected"
        case .idle, .ended, .failed: "Not connected"
        }
    }
}

/// The launch button floating over the terminal. While the dock is on screen the dock's orb is the way in, so
/// this one steps aside (and under the voice screen too); once the dock is swiped away it comes back, with its live dot.
///
/// It can be dragged out of the way of the terminal's text: on release it snaps to the nearer side edge, at the
/// height it was let go, and keeps that place (one for a tall window, one for a wide one) across launches.
struct AgentFloatingLaunchButton: View {
    @ObservedObject var agent: AgentSession
    @State private var store = AgentLaunchPositionStore()
    @State private var dragOffset: CGSize = .zero
    @State private var isDragging = false
    @State private var ignoresTapsUntil = Date.distantPast

    var body: some View {
        GeometryReader { proxy in
            // Nor under the voice screen, which has its own way back.
            if !AgentDockView.isShown(phase: agent.phase, presentation: agent.presentation), agent.presentation != .voice {
                let size = proxy.size
                let orientation = AgentLaunchPosition.Orientation(size: size)
                let position = store.position(for: orientation)
                let center = position.center(in: size)
                AgentLaunchButton(agent: agent, shouldLaunch: { !isDragging && Date() > ignoresTapsUntil })
                    .ghosttyChromeGlass(in: Circle(), isInteractive: true)
                    // A drag moves the button. It runs alongside the button's own tap, which then ignores the
                    // release that ends the drag.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 6, coordinateSpace: .global)
                            .onChanged { value in
                                isDragging = true
                                dragOffset = value.translation
                            }
                            .onEnded { value in
                                let dropped = CGPoint(x: center.x + value.translation.width, y: center.y + value.translation.height)
                                store.set(AgentLaunchPosition.snapped(center: dropped, in: size), for: orientation)
                                dragOffset = .zero
                                isDragging = false
                                ignoresTapsUntil = Date().addingTimeInterval(0.3)
                            }
                    )
                    .position(x: center.x + dragOffset.width, y: center.y + dragOffset.height)
            }
        }
    }
}

/// Where the floating launch button rests: against a side edge, at a height measured from the top of the safe
/// area its overlay is laid out in.
struct AgentLaunchPosition: Codable, Equatable {
    enum Side: String, Codable { case leading, trailing }
    /// Which saved place applies. It follows the shape of the area the button is laid out in, not the device's
    /// orientation: a portrait iPad running Remux in a wide window uses the landscape place, and a landscape
    /// iPad in a narrow Split View or Slide Over window uses the portrait one.
    enum Orientation: String {
        case portrait, landscape

        init(size: CGSize) { self = size.width > size.height ? .landscape : .portrait }

        var defaultsKey: String { "agent.launch.position.\(rawValue)" }
    }

    var side: Side
    /// The top of the button, from the top of the safe area.
    var top: CGFloat

    static let `default` = AgentLaunchPosition(side: .trailing, top: margin)

    static let buttonSize = CGSize(width: 38, height: 36)
    static let margin: CGFloat = 8
    static let edgeInset: CGFloat = 12
    /// Kept clear at the bottom for the terminal's toolbar keys.
    static let bottomReserve: CGFloat = GhosttyKeyboardChromeSizing.baselineHeight + 12

    /// The button's centre in a safe area of `size`, kept inside it and above the toolbar keys.
    func center(in size: CGSize) -> CGPoint {
        let half = CGSize(width: Self.buttonSize.width / 2, height: Self.buttonSize.height / 2)
        let x = side == .leading ? Self.edgeInset + half.width : size.width - Self.edgeInset - half.width
        let maxTop = max(Self.margin, size.height - Self.bottomReserve - Self.buttonSize.height)
        let clampedTop = min(max(top, Self.margin), maxTop)
        return CGPoint(x: x, y: clampedTop + half.height)
    }

    /// The rest position for a button let go with its centre at `center`: the nearer side, at that height.
    static func snapped(center: CGPoint, in size: CGSize) -> AgentLaunchPosition {
        let side: Side = center.x < size.width / 2 ? .leading : .trailing
        let proposed = AgentLaunchPosition(side: side, top: center.y - buttonSize.height / 2)
        // Store the clamped height, so the place is the one the user saw it settle into.
        return AgentLaunchPosition(side: side, top: proposed.center(in: size).y - buttonSize.height / 2)
    }
}

/// Keeps the floating launch button's position per orientation in UserDefaults.
@Observable @MainActor final class AgentLaunchPositionStore {
    private let defaults: UserDefaults
    private var positions: [AgentLaunchPosition.Orientation: AgentLaunchPosition] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
#if DEBUG || REMUX_LIVE_UI_TESTING
        _ = Self.resetForUITestsOnce
#endif
    }

#if DEBUG || REMUX_LIVE_UI_TESTING
    /// Under UI tests (`REMUX_UI_TESTING=1`) the stored positions are forgotten once per launch, so each test
    /// starts from the default place; `REMUX_UI_TEST_KEEP_LAUNCH_POSITION=1` keeps them, for a relaunch.
    private static let resetForUITestsOnce: Void = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["REMUX_UI_TESTING"] == "1",
              environment["REMUX_UI_TEST_KEEP_LAUNCH_POSITION"] != "1" else { return }
        for orientation in [AgentLaunchPosition.Orientation.portrait, .landscape] {
            UserDefaults.standard.removeObject(forKey: orientation.defaultsKey)
        }
    }()
#endif

    func position(for orientation: AgentLaunchPosition.Orientation) -> AgentLaunchPosition {
        if let position = positions[orientation] { return position }
        let stored = defaults.data(forKey: orientation.defaultsKey)
            .flatMap { try? JSONDecoder().decode(AgentLaunchPosition.self, from: $0) }
        return stored ?? .default
    }

    func set(_ position: AgentLaunchPosition, for orientation: AgentLaunchPosition.Orientation) {
        positions[orientation] = position
        if let data = try? JSONEncoder().encode(position) {
            defaults.set(data, forKey: orientation.defaultsKey)
        }
    }
}
