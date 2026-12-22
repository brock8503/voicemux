import UIKit
import XCTest
@testable import VoiceMux

/// Two sessions on the simulated server stay open together: Home lists both as running (was VoiceMuxAppUITests'
/// testCanKeepMultipleSimulatorSessionsActive).
@MainActor
final class MultipleSimulatorSessionsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            AppHarness.root?.endEditing(true)
            AppHarness.tearDown()
        }
    }

    func testCanKeepMultipleSimulatorSessionsActive() {
        Sched2.watchKeyboard()
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15), "the library never showed its resume row")
        guard Sched2.button("terminal.toolbar-key.0", timeout: 15) != nil else { return }
        openHomeFromTerminal()

        XCTAssertTrue(TouchDriver.tap("library.active-session.show"), "no running session on Home")
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 5), "the running session didn't open")
        openHomeFromTerminal()

        openNewSessionFromLibrary()
        XCTAssertNotNil(AXDriver.waitFor("connection.session", timeout: 2), "no session field")
        XCTAssertNil(AXDriver.waitFor("connection.name", timeout: 0.5), "a new session asked for a server name")
        XCTAssertNil(AXDriver.find("connection.password"), "a new session asked for a password")
        guard Sched2.tapToFocus("connection.session") else { return }
        Sched2.typeKeys("logs")
        XCTAssertTrue(
            AppHarness.spin(timeout: 5) { (AXDriver.textInput("connection.session") as? UITextField)?.text == "logs" },
            "the session field didn't take the name"
        )
        // Match the UI test's swipe in the form before Start. Wait for the software keyboard first:
        // a stationary accessibility frame alone doesn't mean the sheet is ready for a touch.
        guard let keyboard = KeyboardDriver.waitForShown() else { return }
        TouchDriver.drag(
            from: CGPoint(x: keyboard.midX, y: keyboard.minY - 30),
            to: CGPoint(x: keyboard.midX, y: keyboard.minY / 2)
        )
        startSession()
        openHomeFromTerminal()

        let running = AppHarness.spin(timeout: 5) {
            AXDriver.findAll { $0 == "library.active-session.show" }.count >= 2
        }
        XCTAssertTrue(running, "Home doesn't list both sessions as running")
    }

    private func startSession() {
        Sched2.button("connection.save", timeout: 2)
        let startEnabled = AppHarness.spin(timeout: 2) {
            AXDriver.find("connection.save").map(AXDriver.isEnabled) == true
        }
        XCTAssertTrue(startEnabled, "Start stayed disabled with the name typed")
        // One finger on Start, as the UI test tapped it once, after Start has held still: a touch can land while the
        // sheet still moves with the keyboard and do nothing (run 20261220-123448), which fails here.
        guard let start = stillFrame("connection.save") else { return XCTFail("Start never settled and hit-tested") }
        TouchDriver.tap(at: CGPoint(x: start.midX, y: start.midY))
        if AXDriver.waitFor("terminal.screen", timeout: 10) == nil {
            // What the model made of the Start, to tell a touch that never reached it from a save that failed.
            let model = AppHarness.model
            let setup = model?.connectionSetup
            XCTFail("""
                the new session didn't open after one touch on Start: state \(String(describing: model?.state)), \
                setup open \(setup != nil), name \(setup?.draft.sessionName ?? "-"), \
                issue \(String(describing: setup?.submissionIssue)), \
                in progress \(String(describing: model?.isSetupActionInProgress))
                """)
        }
    }

    /// Home through the navigation button, touched at the trailing end of its row as the UI test's goHomeThroughMenu
    /// did: while a session opens the button's frame can span the whole top row.
    private func openHomeFromTerminal(line: UInt = #line) {
        guard Sched2.button("terminal.navigation", timeout: 5, line: line) != nil,
              let frame = AXDriver.waitForSettled("terminal.navigation", timeout: 5)?.accessibilityFrame else {
            return XCTFail("no navigation button", line: line)
        }
        AppHarness.waitForTransitions()
        TouchDriver.tap(at: CGPoint(x: frame.maxX - frame.height / 2, y: frame.midY))
        Sched2.button("terminal.navigation.home", timeout: 3, line: line)
        XCTAssertTrue(TouchDriver.tap("terminal.navigation.home", timeout: 3), "no Home button", line: line)
        XCTAssertNotNil(AXDriver.waitFor("library.list", timeout: 5), "Home didn't come up", line: line)
    }

    /// The server's New Session, from Home's toolbar or the server's detail.
    private func openNewSessionFromLibrary() {
        if AXDriver.waitFor("library.server.new-session.toolbar", timeout: 1) != nil {
            Sched2.button("library.server.new-session.toolbar", timeout: 5)
            XCTAssertTrue(TouchDriver.tap("library.server.new-session.toolbar"))
            return
        }
        guard let server = AXDriver.waitForSettled("library.server.row", timeout: 3)?.accessibilityFrame else {
            return XCTFail("no server row")
        }
        TouchDriver.tap(at: CGPoint(x: server.minX + server.width * 0.78, y: server.midY))
        Sched2.button("library.server.new-session.toolbar", timeout: 2)
        XCTAssertTrue(TouchDriver.tap("library.server.new-session.toolbar", timeout: 2), "no New Session")
    }

    /// `key`'s frame once it and the transitions under it have held still for a quarter second.
    private func stillFrame(_ key: String) -> CGRect? {
        AppHarness.waitForTransitions()
        var last = CGRect.null
        var stillSince = Date.distantFuture
        let still = AppHarness.spin(timeout: 3) {
            guard let button = AXDriver.find(key), AXDriver.isHittable(button) else {
                stillSince = .distantFuture
                return false
            }
            let frame = button.accessibilityFrame
            defer { last = frame }
            guard !frame.isNull, frame == last else {
                stillSince = .distantFuture
                return false
            }
            if stillSince == .distantFuture { stillSince = Date() }
            return Date().timeIntervalSince(stillSince) >= 0.25
        }
        return still ? AXDriver.find(key)?.accessibilityFrame : nil
    }
}
