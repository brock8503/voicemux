import UIKit
import XCTest

@testable import VoiceMux

/// The keyboard's place as heard app-wide, which a terminal screen reads back its overlap from after a time it didn't
/// listen (behind another session's screen, or under a sheet that takes the keyboard's notifications itself).
@MainActor
final class GhosttyKeyboardFrameTrackerTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 402, height: 874)

    private func post(
        _ name: Notification.Name, frame: CGRect?, duration: Double? = nil, curve: Int? = nil,
        on center: NotificationCenter
    ) {
        var info: [AnyHashable: Any] = frame.map { [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: $0)] } ?? [:]
        if let duration { info[UIResponder.keyboardAnimationDurationUserInfoKey] = NSNumber(value: duration) }
        if let curve { info[UIResponder.keyboardAnimationCurveUserInfoKey] = NSNumber(value: curve) }
        center.post(name: name, object: nil, userInfo: info)
    }

    func testNoKeyboardHeardOfCoversNothing() {
        let tracker = GhosttyKeyboardFrameTracker(center: NotificationCenter())
        XCTAssertNil(tracker.lastFrameEnd)
        XCTAssertEqual(tracker.overlapHeight(in: screen), 0)
    }

    /// The keyboard came up while the screen wasn't listening, and went while it still wasn't: the screen reads
    /// back what is there now, nothing.
    func testTheOverlapFollowsTheKeyboardsLastFrame() {
        let center = NotificationCenter()
        let tracker = GhosttyKeyboardFrameTracker(center: center)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: CGRect(x: 0, y: 538, width: 402, height: 336), on: center)
        XCTAssertEqual(tracker.overlapHeight(in: screen), 336)
        post(UIResponder.keyboardWillHideNotification, frame: CGRect(x: 0, y: 874, width: 402, height: 336), on: center)
        XCTAssertEqual(tracker.overlapHeight(in: screen), 0)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: CGRect(x: 0, y: 538, width: 402, height: 336), on: center)
        // A hide that gives no frame still means no keyboard.
        post(UIResponder.keyboardDidHideNotification, frame: nil, on: center)
        XCTAssertEqual(tracker.overlapHeight(in: screen), 0)
    }

    /// The keyboard's move is kept with its frame, so a slide can follow its curve while it runs.
    func testTheKeyboardsMoveIsKeptWhileItRuns() throws {
        let center = NotificationCenter()
        let tracker = GhosttyKeyboardFrameTracker(center: center)
        XCTAssertNil(tracker.runningAnimation(at: CACurrentMediaTime()))
        post(UIResponder.keyboardWillChangeFrameNotification, frame: CGRect(x: 0, y: 538, width: 402, height: 336),
             duration: 0.5, curve: 7, on: center)
        let move = try XCTUnwrap(tracker.lastAnimation)
        XCTAssertEqual(move.duration, 0.5)
        XCTAssertEqual(move.curve, 7)
        XCTAssertEqual(move.beganAt, tracker.changedAt)
        XCTAssertEqual(tracker.runningAnimation(at: move.beganAt + 0.25), move)
        XCTAssertNil(tracker.runningAnimation(at: move.beganAt + 0.5))
        XCTAssertNil(tracker.runningAnimation(at: move.beganAt - 0.1))

        // A repeat of the frame it already rests at is no new move.
        post(UIResponder.keyboardWillChangeFrameNotification, frame: CGRect(x: 0, y: 538, width: 402, height: 336),
             duration: 0.5, curve: 7, on: center)
        XCTAssertEqual(tracker.lastAnimation, move)
    }

    /// A hardware keyboard's notifications come with no duration: nothing runs.
    func testAMoveWithNoDurationDoesNotRun() {
        let center = NotificationCenter()
        let tracker = GhosttyKeyboardFrameTracker(center: center)
        post(UIResponder.keyboardWillChangeFrameNotification, frame: CGRect(x: 0, y: 800, width: 402, height: 74),
             on: center)
        XCTAssertEqual(tracker.lastAnimation?.duration, 0)
        XCTAssertNil(tracker.runningAnimation(at: tracker.changedAt))
    }
}
