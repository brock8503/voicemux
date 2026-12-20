import UIKit
import XCTest

/// Real touches for what accessibility can't drive: toolbar buttons, drags and scrolls. Each touch goes through
/// UIApplication.sendEvent as the screen's would, built with KIF's touch additions (Support/KIF, Apache 2.0).
@MainActor
enum TouchDriver {
    /// A tap at `point`, in screen coordinates, as a finger's: down, held about as long as a finger's tap (a list
    /// in a scroll view holds a touch back from its rows for a moment), then up.
    static func tap(at point: CGPoint) {
        guard let touch = touch(at: point) else { return }
        touch.setPhaseAndUpdateTimestamp(.began)
        send([touch])
        AppHarness.spin(timeout: 0.1)
        touch.setPhaseAndUpdateTimestamp(.ended)
        send([touch])
        AppHarness.spin(timeout: 0.1)
    }

    /// A tap at the centre of `key`'s element, once its frame holds still (a sheet or push animates it in).
    @discardableResult
    static func tap(_ key: String, timeout: TimeInterval = 5) -> Bool {
        guard let element = AXDriver.waitForSettled(key, timeout: timeout) else {
            XCTFail("no \(key) to tap")
            return false
        }
        AppHarness.waitForTransitions()
        let frame = element.accessibilityFrame
        tap(at: CGPoint(x: frame.midX, y: frame.midY))
        return true
    }

    /// A finger held on the centre of `key`'s element for `duration`, then lifted: a long press, for context menus.
    @discardableResult
    static func longPress(_ key: String, duration: TimeInterval = 1, timeout: TimeInterval = 5) -> Bool {
        guard let element = AXDriver.waitForSettled(key, timeout: timeout) else {
            XCTFail("no \(key) to press")
            return false
        }
        AppHarness.waitForTransitions()
        let frame = element.accessibilityFrame
        return longPress(at: CGPoint(x: frame.midX, y: frame.midY), duration: duration)
    }

    /// A finger held still at `point`, in screen coordinates, for `duration`, then lifted, as XCUITest's
    /// press(forDuration:) on a coordinate.
    @discardableResult
    static func longPress(at point: CGPoint, duration: TimeInterval = 1) -> Bool {
        guard let touch = touch(at: point) else { return false }
        touch.setPhaseAndUpdateTimestamp(.began)
        send([touch])
        AppHarness.spin(timeout: duration)
        touch.setPhaseAndUpdateTimestamp(.ended)
        send([touch])
        AppHarness.spin(timeout: 0.1)
        return true
    }

    /// A horizontal swipe across `key`'s element, from `start` to `end` of its width (0 its leading edge, 1 its
    /// trailing one, beyond them off it) along its middle, in `steps` moves `stepDelay` apart: few and close
    /// for a fast fling, as a full swipe takes; the default is slow enough to stop at the row's actions.
    @discardableResult
    static func swipe(
        _ key: String, from start: CGFloat, to end: CGFloat, steps: Int = 20, stepDelay: TimeInterval = 0.02,
        timeout: TimeInterval = 5
    ) -> Bool {
        guard let element = AXDriver.waitForSettled(key, timeout: timeout) else {
            XCTFail("no \(key) to swipe")
            return false
        }
        let frame = element.accessibilityFrame
        // A row whose swipe is open has slid aside, so its frame can start off the screen: start on it.
        let width = AppHarness.root?.bounds.width ?? frame.maxX
        let startX = min(max(frame.minX + frame.width * start, 8), width - 8)
        drag(
            from: CGPoint(x: startX, y: frame.midY),
            to: CGPoint(x: frame.minX + frame.width * end, y: frame.midY), steps: steps, stepDelay: stepDelay
        )
        AppHarness.spin(timeout: 0.4)
        return true
    }

    /// A finger put down at `start`, held for `hold` (a list's drag to reorder waits for one), moved to `end` in
    /// `steps` moves `stepDelay` apart, then lifted.
    static func drag(
        from start: CGPoint, to end: CGPoint, hold: TimeInterval = 0, steps: Int = 20, stepDelay: TimeInterval = 0.01
    ) {
        guard let touch = touch(at: start) else { return }
        touch.setPhaseAndUpdateTimestamp(.began)
        send([touch])
        AppHarness.spin(timeout: max(hold, stepDelay))
        for step in 1...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            touch.setLocationInWindow(touch.window?.convert(point, from: nil) ?? point)
            touch.setPhaseAndUpdateTimestamp(.moved)
            send([touch])
            AppHarness.spin(timeout: stepDelay)
        }
        touch.setPhaseAndUpdateTimestamp(.ended)
        send([touch])
        AppHarness.spin(timeout: 0.1)
    }

    /// A touch on the view under `point` in the topmost window that takes it, as the screen's hit test picks it.
    private static func touch(at point: CGPoint) -> UITouch? {
        for window in AppHarness.touchableWindows {
            let local = window.convert(point, from: nil)
            if let view = window.hitTest(local, with: nil) {
                return UITouch(at: view.convert(point, from: nil), in: view)
            }
        }
        XCTFail("nothing on screen at \(point)")
        return nil
    }

    private static func send(_ touches: [UITouch]) {
        guard let event = UIApplication.shared._touchesEvent() else { return XCTFail("no touches event") }
        event._clearTouches()
        event.kif_setEvent(withTouches: touches)
        for touch in touches { event._add(touch, forDelayedDelivery: false) }
        UIApplication.shared.sendEvent(event)
    }
}
