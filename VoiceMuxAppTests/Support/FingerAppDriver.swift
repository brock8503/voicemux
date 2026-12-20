import UIKit
import XCTest

/// Fingers for gestures `TouchDriver` has no shape for: one held still at the end of a drag before it lifts (so the
/// scroll doesn't coast), with a read while it is held, and a fast fling. Touches go through UIApplication.sendEvent
/// as TouchDriver's do (KIF's touch additions, Support/KIF).
@MainActor
enum FingerAppDriver {
    /// A finger down at `start`, held `press`, moved to `end` over `duration` in moves about 10 ms apart, held still
    /// `hold`, then lifted. `whileHeld` runs once the hold has started, with the finger still down.
    static func drag(
        from start: CGPoint, to end: CGPoint, press: TimeInterval = 0.05, duration: TimeInterval = 0.3,
        hold: TimeInterval = 0, whileHeld: (() -> Void)? = nil
    ) {
        guard let touch = touch(at: start) else { return }
        touch.setPhaseAndUpdateTimestamp(.began)
        send(touch)
        AppHarness.spin(timeout: press)
        let steps = max(2, Int(duration / 0.01))
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            touch.setLocationInWindow(touch.window?.convert(point, from: nil) ?? point)
            touch.setPhaseAndUpdateTimestamp(.moved)
            send(touch)
            RunLoop.current.run(until: Date().addingTimeInterval(duration / Double(steps)))
        }
        if hold > 0 {
            // A resting finger sends a stationary touch, so the pan's velocity falls to nothing before the lift.
            touch.setPhaseAndUpdateTimestamp(.stationary)
            send(touch)
            let deadline = Date().addingTimeInterval(hold)
            if let whileHeld {
                AppHarness.spin(timeout: min(hold / 2, 1.5))
                whileHeld()
            }
            AppHarness.spin(timeout: max(0, deadline.timeIntervalSinceNow))
            touch.setPhaseAndUpdateTimestamp(.moved)
            send(touch)
        }
        touch.setPhaseAndUpdateTimestamp(.ended)
        send(touch)
        AppHarness.spin(timeout: 0.1)
    }

    /// A fast flick from `start` to `end` in `duration`, lifted while moving, so the scroll coasts.
    static func fling(from start: CGPoint, to end: CGPoint, duration: TimeInterval = 0.1) {
        drag(from: start, to: end, press: 0.02, duration: duration)
    }

    private static func touch(at point: CGPoint) -> UITouch? {
        for window in AppHarness.touchableWindows {
            if let view = window.hitTest(window.convert(point, from: nil), with: nil) {
                return UITouch(at: view.convert(point, from: nil), in: view)
            }
        }
        XCTFail("nothing on screen at \(point)")
        return nil
    }

    private static func send(_ touch: UITouch) {
        guard let event = UIApplication.shared._touchesEvent() else { return XCTFail("no touches event") }
        event._clearTouches()
        event.kif_setEvent(withTouches: [touch])
        event._add(touch, forDelayedDelivery: false)
        UIApplication.shared.sendEvent(event)
    }
}
