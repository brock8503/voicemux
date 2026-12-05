import CoreGraphics
import QuartzCore
import UIKit

/// The keyboard's move to its last end frame: when it began (`CACurrentMediaTime`), how long it takes and its
/// `UIView.AnimationCurve` raw value (7, the system's own spring, for the software keyboard).
struct GhosttyKeyboardAnimation: Equatable {
    var beganAt: TimeInterval
    var duration: TimeInterval
    var curve: Int

    /// Whether the keyboard is still moving at `now`.
    func isRunning(at now: TimeInterval) -> Bool {
        duration > 0 && now >= beganAt && now < beganAt + duration
    }
}

/// Where the software keyboard last said it would end up, heard app-wide. A terminal screen hears the keyboard's
/// notifications only while it is in front and no sheet of its own takes them (the shortcut settings, a preview),
/// so the overlap it keeps goes stale whenever the keyboard moves outside that time; this is what it reads its
/// overlap back from when it hears them again.
@MainActor
final class GhosttyKeyboardFrameTracker {
    static let shared = GhosttyKeyboardFrameTracker(center: .default)

    /// The keyboard's end frame from its last notification, in screen coordinates; nil before any.
    private(set) var lastFrameEnd: CGRect?
    /// When it last changed (`CACurrentMediaTime`), for the slide's log line.
    private(set) var changedAt: TimeInterval = 0
    /// How the keyboard moves to `lastFrameEnd`, so what follows it can move with it; nil before any move.
    private(set) var lastAnimation: GhosttyKeyboardAnimation?
    private var observers: [NSObjectProtocol] = []

    init(center: NotificationCenter) {
        for name in [
            UIResponder.keyboardWillChangeFrameNotification,
            UIResponder.keyboardWillHideNotification,
            UIResponder.keyboardDidHideNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let frameEnd = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?
                    .cgRectValue
                // Hidden with no frame given: off the screen.
                let hidden = notification.name != UIResponder.keyboardWillChangeFrameNotification
                let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?
                    .doubleValue ?? 0
                let curve = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?
                    .intValue ?? UIView.AnimationCurve.easeInOut.rawValue
                MainActor.assumeIsolated {
                    self?.record(frameEnd ?? (hidden ? .zero : nil), duration: duration, curve: curve)
                }
            })
        }
    }

    private func record(_ frameEnd: CGRect?, duration: TimeInterval, curve: Int) {
        guard let frameEnd, frameEnd != lastFrameEnd else { return }
        lastFrameEnd = frameEnd
        changedAt = CACurrentMediaTime()
        lastAnimation = GhosttyKeyboardAnimation(beganAt: changedAt, duration: max(duration, 0), curve: curve)
    }

    /// The keyboard's move, while it is still under way at `now`.
    func runningAnimation(at now: TimeInterval) -> GhosttyKeyboardAnimation? {
        lastAnimation.flatMap { $0.isRunning(at: now) ? $0 : nil }
    }

    /// How far the keyboard covers `screenBounds` from its bottom edge now, as the screen's own notification
    /// handling measures it; 0 with no keyboard heard of.
    func overlapHeight(in screenBounds: CGRect) -> CGFloat {
        guard let lastFrameEnd else { return 0 }
        return GhosttyViewportSizing.normalizedHeight(
            GhosttySoftwareKeyboardVisibility.visibleOverlapHeight(frameEnd: lastFrameEnd, screenBounds: screenBounds)
        )
    }
}
