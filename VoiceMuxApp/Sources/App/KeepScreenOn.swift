import SwiftUI
import UIKit

/// Why the screen is being kept on. Each source sets and clears only its own reason.
enum ScreenAwakeReason: Hashable, Sendable {
    /// Settings' Keep Screen On.
    case keepScreenOn
    /// A composer is dictating, the terminal's or the agent drawer's (one reason per controller), so a long
    /// dictation isn't cut off by the lock.
    case dictation(ObjectIdentifier)
    /// The agent's voice conversation is connecting or live.
    case voiceSession

    /// How the log names it.
    var logName: String {
        switch self {
        case .keepScreenOn: "keepScreenOn"
        case .dictation: "dictating"
        case .voiceSession: "voiceSession"
        }
    }
}

/// Where the screen policy lands: UIKit's idle timer, which the tests replace.
@MainActor protocol IdleTimerControlling: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: IdleTimerControlling {}

/// The one owner of `isIdleTimerDisabled`. The screen stays on while the app is active and any reason holds,
/// so Keep Screen On and dictation or voice can't undo each other: when dictation ends the timer goes back to
/// what Keep Screen On says, and in the background it is always on again.
@MainActor final class ScreenAwakeController: ObservableObject {
    static let shared = ScreenAwakeController()

    /// Whether the idle timer is held off now, for the UI tests' marker.
    @Published private(set) var isHoldingScreenOn = false

    private(set) var reasons: Set<ScreenAwakeReason> = []
    private(set) var isAppActive = true
    private let idleTimer: () -> IdleTimerControlling

    init(idleTimer: @escaping () -> IdleTimerControlling = { UIApplication.shared }) {
        self.idleTimer = idleTimer
    }

    var disablesIdleTimer: Bool { isAppActive && !reasons.isEmpty }

    func set(_ reason: ScreenAwakeReason, _ isActive: Bool) {
        let changed = isActive ? reasons.insert(reason).inserted : reasons.remove(reason) != nil
        if changed { apply() }
    }

    func setAppActive(_ isActive: Bool) {
        guard isAppActive != isActive else { return }
        isAppActive = isActive
        apply()
    }

    private func apply() {
        let timer = idleTimer()
        let disabled = disablesIdleTimer
        isHoldingScreenOn = disabled
        guard timer.isIdleTimerDisabled != disabled else { return }
        timer.isIdleTimerDisabled = disabled
        VoiceMuxLog.info(.app, "screen.idleTimer", ["disabled": disabled, "reason": reasonDescription])
    }

    /// "dictating,keepScreenOn", "background", or "none".
    private var reasonDescription: String {
        guard isAppActive else { return "background" }
        let names = Set(reasons.map(\.logName)).sorted()
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }
}

/// Reports Keep Screen On and whether the app is active to `ScreenAwakeController`.
struct KeepScreenOnModifier: ViewModifier {
    let keepsScreenOn: Bool
    var controller: ScreenAwakeController = .shared
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: keepsScreenOn, initial: true) { _, keepsScreenOn in
                controller.set(.keepScreenOn, keepsScreenOn)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                controller.setAppActive(phase == .active)
            }
    }
}

#if DEBUG
/// Under UI testing, says whether the screen is held on: XCUITest can't read the idle timer.
struct ScreenAwakeTestMarker: View {
    @ObservedObject var controller: ScreenAwakeController = .shared

    var body: some View {
        if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Screen held on")
                .accessibilityValue(controller.isHoldingScreenOn ? "on" : "off")
                .accessibilityIdentifier("screen.awake")
        }
    }
}
#endif

extension View {
    /// Keeps the screen on while the app is active, when `keepsScreenOn` is set; dictation and voice add their
    /// own reasons (`ScreenAwakeController`).
    func keepsScreenOn(_ keepsScreenOn: Bool) -> some View {
        modifier(KeepScreenOnModifier(keepsScreenOn: keepsScreenOn))
    }
}
