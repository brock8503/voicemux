import UIKit
import XCTest
@testable import VoiceMux

/// The last screen's still when SwiftUI makes a new container for it before it tears down the old one, as it
/// does when a failure's card gives way to the reconnecting status.
@MainActor
final class GhosttyFrozenFrameMountTests: XCTestCase {
    func testAnUpdateOfTheOldContainerLeavesTheStillInTheNewOne() {
        let still = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 30))
        let old = UIView()
        let new = UIView()
        GhosttyFrozenFrameMount.mount(still, in: old)
        GhosttyFrozenFrameMount.mount(still, in: new)

        GhosttyFrozenFrameMount.remount(still, in: old)

        XCTAssertTrue(still.superview === new, "the container going away took the still back")
    }

    func testTheNewContainerKeepsTheStillOnItsOwnUpdate() {
        let still = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 30))
        let old = UIView()
        let new = UIView()
        GhosttyFrozenFrameMount.mount(still, in: old)
        GhosttyFrozenFrameMount.mount(still, in: new)
        GhosttyFrozenFrameMount.remount(still, in: old)

        GhosttyFrozenFrameMount.remount(still, in: new)

        XCTAssertTrue(still.superview === new)
        XCTAssertEqual(still.frame, CGRect(x: 0, y: 0, width: 40, height: 30))
    }

    func testAContainerTakesTheStillBackOnceTheNewerOneIsGone() {
        let still = UIView(frame: CGRect(x: 0, y: 0, width: 40, height: 30))
        let old = UIView()
        GhosttyFrozenFrameMount.mount(still, in: old)
        autoreleasepool {
            let new = UIView()
            GhosttyFrozenFrameMount.mount(still, in: new)
            still.removeFromSuperview()
        }

        GhosttyFrozenFrameMount.remount(still, in: old)

        XCTAssertTrue(still.superview === old)
    }
}
