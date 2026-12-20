import UIKit
import XCTest

/// Keeps what the screen showed when an in-app test fails: a screenshot and the accessibility tree, attached
/// to the test once, at its first failure. A flake on a shared Mac then says what was up when it failed.
/// XCTest tells its observers on the main thread, where the in-app tests run.
@MainActor
final class FailureCapture: NSObject, @preconcurrency XCTestObservation {
    private static let shared = FailureCapture()
    private static var installed = false
    private var captured = Set<ObjectIdentifier>()

    static func install() {
        guard !installed else { return }
        installed = true
        XCTestObservationCenter.shared.addTestObserver(shared)
    }

    func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) {
        guard AppHarness.root != nil, captured.insert(ObjectIdentifier(testCase)).inserted else { return }
        AppHarness.attachScreenshot("failure-screen", to: testCase)
        let tree = XCTAttachment(string: AXDriver.treeDescription())
        tree.name = "failure-accessibility-tree"
        tree.lifetime = .keepAlways
        testCase.add(tree)
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        captured.remove(ObjectIdentifier(testCase))
    }
}
