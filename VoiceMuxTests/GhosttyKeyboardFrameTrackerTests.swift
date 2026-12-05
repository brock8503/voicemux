import UIKit
import XCTest

@testable import VoiceMux

/// The keyboard's place as heard app-wide, which a terminal screen reads back its overlap from after a time it didn't
/// listen (behind another session's screen, or under a sheet that takes the keyboard's notifications itself).
@MainActor
final class GhosttyKeyboardFrameTrackerTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 402, height: 874)

    private func post(_ name: Notification.Name, frame: CGRect?, on center: NotificationCenter) {
        let info: [AnyHashable: Any] = frame.map { [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: $0)] } ?? [:]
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
}
