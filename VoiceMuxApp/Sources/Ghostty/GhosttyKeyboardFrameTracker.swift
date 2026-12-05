import CoreGraphics
import QuartzCore
import UIKit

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
                MainActor.assumeIsolated {
                    self?.record(frameEnd ?? (hidden ? .zero : nil))
                }
            })
        }
    }

    private func record(_ frameEnd: CGRect?) {
        guard let frameEnd, frameEnd != lastFrameEnd else { return }
        lastFrameEnd = frameEnd
        changedAt = CACurrentMediaTime()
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
