import UIKit
import XCTest
@testable import VoiceMux

/// Pulling a server form asks about unsaved typing. A session name alone never needs confirmation.
@MainActor
final class ServerFormPullAppTests: XCTestCase {
    private let addServer = "library.empty.add-server"
    private let serverName = "connection.name"
    private let sessionName = "connection.session"
    private let discard = "connection.discard"

    override func setUp() async throws {
        await MainActor.run { KeyboardAppProbe.install() }
    }

    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "keyboard still up at teardown")
            AppHarness.tearDown()
        }
    }

    func testServerFormClosesOnPullAndAsksBeforeDiscardingTyping() throws {
        AppHarness.launch([:])
        let window = try XCTUnwrap(AppHarness.root)
        _ = try openServer()
        pullServer(in: window)
        XCTAssertTrue(AXDriver.waitForAbsence(serverName, timeout: 5), "the empty form didn't close")

        let name = try openServer()
        try type("Draft server", into: name, key: serverName)
        pullServer(in: window)
        let question = try XCTUnwrap(AXDriver.waitFor(discard, timeout: 5), "typed server pull didn't ask first")
        XCTAssertTrue(Sched2.isButton(question))
        try checkDialogText("Discard Changes?")
        try checkDialogText("The new server won't be saved.")
        try tapButton("connection.keep-editing")
        XCTAssertTrue(AXDriver.waitForAbsence(discard, timeout: 5), "Keep Editing didn't close the question")
        let kept = try XCTUnwrap(AXDriver.textInput(serverName) as? UITextField)
        XCTAssertEqual(kept.text, "Draft server", "Keep Editing lost the typing")

        pullServer(in: window)
        let again = try XCTUnwrap(AXDriver.waitFor(discard, timeout: 5), "the second pull didn't ask")
        XCTAssertTrue(Sched2.isButton(again))
        XCTAssertTrue(TouchDriver.tap(discard))
        XCTAssertTrue(AXDriver.waitForAbsence(serverName, timeout: 5), "Discard didn't close the form")
        _ = try XCTUnwrap(Sched2.button(addServer, timeout: 5))
    }

    func testSessionFormClosesWithoutAskingEvenTypedIn() throws {
        AppHarness.launch([
            "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
            "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
            "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
            "VOICEMUX_DEBUG_SERVER_PASSWORD": "password"
        ])
        let window = try XCTUnwrap(AppHarness.root)
        try openFirstServer(in: window)
        try openAndTypeSession()
        let bar = try XCTUnwrap(AXDriver.navigationBar("New Session", timeout: 2))
        let bounds = bar.convert(bar.bounds, to: nil)
        let start = CGPoint(x: bounds.midX, y: bounds.midY)
        pull(from: start, to: point(in: window, fraction: 0.98))
        let closed = AXDriver.waitForAbsence(sessionName, timeout: 5)
        XCTAssertTrue(closed, "pulling down the typed-in session form didn't close it")
        XCTAssertNil(AXDriver.find(discard), "the session form asked before discarding on pull")
        guard closed else { return }

        try openAndTypeSession()
        try tapButton("connection.cancel")
        XCTAssertTrue(AXDriver.waitForAbsence(sessionName, timeout: 5), "X didn't close the typed-in session form")
        XCTAssertNil(AXDriver.find(discard), "the session form asked before discarding on X")
    }

    private func openServer() throws -> UITextField {
        try tapButton(addServer)
        return try field(serverName, timeout: 2)
    }

    private func openFirstServer(in window: UIWindow) throws {
        var server = try XCTUnwrap(settledFirstServer(timeout: 3), "first server row did not settle")
        if !AXDriver.isHittable(server) {
            FingerAppDriver.fling(from: point(in: window, fraction: 0.75), to: point(in: window, fraction: 0.25))
            server = try XCTUnwrap(settledFirstServer(timeout: 2), "first server row did not settle after swipe")
        }
        let frame = server.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.minX + frame.width * 0.78, y: frame.midY))
    }

    /// Include the pre-touch idle check in the row's original timeout, even on spin's final predicate call.
    private func settledFirstServer(timeout: TimeInterval) -> NSObject? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var previous = CGRect.null
        var since: TimeInterval = 0
        var settled: NSObject?
        let ready = AppHarness.spin(timeout: timeout) {
            guard let row = AXDriver.find(where: { $0 == "library.server.row" }),
                  AppHarness.waitForTransitions(timeout: 0) else {
                previous = .null
                return false
            }
            let frame = row.accessibilityFrame
            let now = ProcessInfo.processInfo.systemUptime
            guard !frame.isEmpty, frame == previous else {
                previous = frame.isEmpty ? .null : frame
                since = now
                return false
            }
            guard now <= deadline, now - since >= 0.1 else { return false }
            settled = row
            return true
        }
        return ready ? settled : nil
    }

    private func openAndTypeSession() throws {
        try tapButton("library.server.new-session.toolbar")
        let name = try field(sessionName, timeout: 5)
        try type("draft", into: name, key: sessionName)
    }

    private func field(_ key: String, timeout: TimeInterval) throws -> UITextField {
        _ = try XCTUnwrap(AXDriver.waitFor(key, timeout: timeout))
        let input = try XCTUnwrap(AXDriver.textInput(key) as? UITextField)
        XCTAssertFalse(input.isSecureTextEntry)
        return input
    }

    private func type(_ draft: String, into field: UITextField, key: String) throws {
        XCTAssertTrue(TouchDriver.tap(key))
        _ = try XCTUnwrap(KeyboardDriver.waitForShown(timeout: 3))
        guard KeyboardAppProbe.isUp && field.isFirstResponder else {
            return XCTFail("the name didn't take the software keyboard")
        }
        for character in draft {
            field.insertText(String(character))
            AppHarness.spin(timeout: 0.05)
        }
        XCTAssertEqual(field.text, draft)
        XCTAssertTrue(KeyboardAppProbe.isUp && field.isFirstResponder)
    }

    private func checkDialogText(_ label: String) throws {
        let text = try XCTUnwrap(AXDriver.findAllByLabel { $0 == label }.first { node in
            node.accessibilityTraits.contains(.staticText)
        }, "missing dialog text: \(label)")
        XCTAssertTrue(text.isAccessibilityElement)
    }

    private func tapButton(_ key: String) throws {
        _ = try XCTUnwrap(Sched2.button(key, timeout: 5))
        XCTAssertTrue(TouchDriver.tap(key))
    }

    private func point(in window: UIWindow, fraction: CGFloat) -> CGPoint {
        let bounds = window.bounds
        let point = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * fraction)
        return window.convert(point, to: nil as UIWindow?)
    }

    private func pullServer(in window: UIWindow) {
        AppHarness.waitForTransitions()
        pull(from: point(in: window, fraction: 0.1), to: point(in: window, fraction: 0.9))
    }

    private func pull(from start: CGPoint, to end: CGPoint) {
        let distance = hypot(end.x - start.x, end.y - start.y)
        FingerAppDriver.drag(from: start, to: end, press: 0.05, duration: TimeInterval(distance / 900), hold: 0)
    }
}
