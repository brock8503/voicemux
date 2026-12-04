import SwiftUI
import UIKit

/// Whether the screen should stay on: only with Keep Screen On set, and only while the app is active, so the
/// phone sleeps as usual once VoiceMux goes to the background or the setting goes off.
struct KeepScreenOnPolicy: Equatable {
    let keepsScreenOn: Bool
    let scenePhase: ScenePhase

    var disablesIdleTimer: Bool { keepsScreenOn && scenePhase == .active }
}

/// Where the policy lands: UIKit's idle timer, which the tests replace.
@MainActor protocol IdleTimerControlling: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: IdleTimerControlling {}

/// Applies Keep Screen On to the app's idle timer as the setting and the scene phase change.
struct KeepScreenOnModifier: ViewModifier {
    let keepsScreenOn: Bool
    var idleTimer: () -> IdleTimerControlling = { UIApplication.shared }
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: KeepScreenOnPolicy(keepsScreenOn: keepsScreenOn, scenePhase: scenePhase), initial: true) {
                _, policy in
                Self.apply(policy, to: idleTimer())
            }
    }

    @MainActor
    static func apply(_ policy: KeepScreenOnPolicy, to idleTimer: IdleTimerControlling) {
        let disabled = policy.disablesIdleTimer
        guard idleTimer.isIdleTimerDisabled != disabled else { return }
        idleTimer.isIdleTimerDisabled = disabled
        VoiceMuxLog.info(.app, "screen.keep-on", ["on": disabled])
    }
}

extension View {
    /// Keeps the screen on while the app is active, when `keepsScreenOn` is set.
    func keepsScreenOn(_ keepsScreenOn: Bool) -> some View {
        modifier(KeepScreenOnModifier(keepsScreenOn: keepsScreenOn))
    }
}
