import UIKit
import XCTest
@testable import VoiceMux

/// Edit Server has no Save: what was changed is saved when the form closes, and a change that can't be saved asks
/// first (the user's call of 2026-12-14). (EditFormsSaveOnCloseUITests' Edit Server tests, moved in process: the X
/// and the question's buttons are real touches. Edit Session stays in XCUI, including the X smoke test.)
@MainActor
final class EditFormsSaveOnCloseAppTests: XCTestCase {
    /// No password: Edit Server would then hold a filled secure field, and iOS offers to save it to Passwords as
    /// the form closes. In process that question outlives the test and covers every test after it; the XCUITests
    /// each ended with their app.
    private let environment = [
        "VOICEMUX_DEBUG_SEED_CONNECTION": "1",
        "VOICEMUX_DEBUG_SERVER_HOST": "example.com",
        "VOICEMUX_DEBUG_SERVER_USERNAME": "tester",
        "VOICEMUX_DEBUG_SERVER_PASSWORD": ""
    ]

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testEditServerSavesItsChangeWhenClosed() {
        AppHarness.launch(environment)
        openEditServer()
        XCTAssertNil(AXDriver.find("connection.save"), "Edit Server still has a Save.")
        enter(" Two", into: "connection.name")
        assertButton(AXDriver.find("connection.cancel"), "connection.cancel")
        XCTAssertTrue(TouchDriver.tap("connection.cancel"))
        XCTAssertTrue(AXDriver.waitForAbsence("connection.name", timeout: 10), "Edit Server didn't close.")
        XCTAssertNil(AXDriver.alert(timeout: 0), "Edit Server asked before saving a valid change.")
        XCTAssertNil(AXDriver.find("connection.discard"), "Edit Server offered to discard a valid change.")
        tapBack()
        XCTAssertTrue(
            waitForLabel(of: "library.server.row", containing: "Two"),
            "The server's new name wasn't saved: \(label(of: "library.server.row"))"
        )
    }

    func testEditServerAsksBeforeClosingOverAPortItCantSave() throws {
        AppHarness.launch(environment)
        openEditServer()
        enter("99999", into: "connection.port")
        assertButton(AXDriver.find("connection.cancel"), "connection.cancel")
        XCTAssertTrue(TouchDriver.tap("connection.cancel"))
        XCTAssertTrue(asks(), "Closing over a bad port didn't ask.")
        Sched2.button("connection.keep-editing")
        AXDriver.tapAlertAction("Keep Editing")
        XCTAssertNotNil(AXDriver.waitFor("connection.port", timeout: 2), "Keep Editing closed the form.")
        XCTAssertEqual(try portText(), "99999", "Keep Editing lost the typed port.")

        assertButton(AXDriver.find("connection.cancel"), "connection.cancel")
        XCTAssertTrue(TouchDriver.tap("connection.cancel"))
        XCTAssertTrue(asks(), "Closing again didn't ask.")
        Sched2.button("connection.discard")
        AXDriver.tapAlertAction("Discard")
        XCTAssertTrue(AXDriver.waitForAbsence("connection.port", timeout: 5), "Discard didn't close the form.")
        openEditServer()
        let reopenedPort = try portText()
        XCTAssertNotEqual(reopenedPort, "99999", "The bad port was saved.")
    }

    // MARK: Helpers

    /// Opens Edit Server from the seeded server's page, going to the page first when Home shows. The page's Edit,
    /// not the row's menu, as the UI test does.
    private func openEditServer(file: StaticString = #filePath, line: UInt = #line) {
        if AXDriver.waitForSettled("library.server.edit", timeout: 1) == nil {
            guard let row = AXDriver.waitForSettled("library.server.row", timeout: 5) else {
                return XCTFail("no server on Home", file: file, line: line)
            }
            let frame = row.accessibilityFrame
            TouchDriver.tap(at: CGPoint(x: frame.minX + frame.width * 0.78, y: frame.midY))
        }
        assertButton(AXDriver.waitForSettled("library.server.edit", timeout: 5), "library.server.edit",
                     file: file, line: line)
        XCTAssertTrue(TouchDriver.tap("library.server.edit"), file: file, line: line)
        XCTAssertNotNil(AXDriver.waitForSettled("connection.name", timeout: 5), "Edit Server didn't open.",
                        file: file, line: line)
        XCTAssertTrue(AXDriver.textInput("connection.name") is UITextField, "the server's name isn't a text field",
                      file: file, line: line)
        AppHarness.waitForTransitions()
    }

    /// The top navigation bar's back button, by a touch at its leading end.
    private func tapBack() {
        AppHarness.waitForTransitions()
        guard let window = AppHarness.root else { return }
        var bars: [UINavigationBar] = []
        func walk(_ view: UIView) {
            if let bar = view as? UINavigationBar, !bar.isHidden, bar.window != nil, bar.backItem != nil {
                bars.append(bar)
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        guard let bar = bars.last else { return XCTFail("no back button") }
        let frame = bar.accessibilityFrame
        let back = AXDriver.elements(inside: bar).first {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.midX < frame.midX
        }
        guard let target = back?.accessibilityFrame else { return XCTFail("no leading Back button") }
        TouchDriver.tap(at: CGPoint(x: target.midX, y: target.midY))
        AppHarness.waitForTransitions()
    }

    private func asks() -> Bool {
        AppHarness.spin(timeout: 3) { AXDriver.alert(timeout: 0) != nil }
    }

    private func portText() throws -> String {
        _ = try XCTUnwrap(AXDriver.waitForSettled("connection.port", timeout: 3), "no port field")
        let field = try XCTUnwrap(AXDriver.textInput("connection.port") as? UITextField)
        _ = try XCTUnwrap(field.window, "the port field is detached")
        return try XCTUnwrap(field.text, "the port isn't readable")
    }

    private func label(of key: String) -> String {
        guard let element = AXDriver.find(key) else { return "" }
        return element.accessibilityLabel ?? ""
    }

    private func waitForLabel(of key: String, containing text: String) -> Bool {
        AppHarness.spin(timeout: 5) { label(of: key).contains(text) }
    }

    /// A bar item can put its identifier on the host and the button trait on the element it wraps.
    private func assertButton(_ element: NSObject?, _ id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let element else { return XCTFail("no \(id)", file: file, line: line) }
        let button = Sched2.hasTrait(id, .button) || AXDriver.elements(inside: element).contains {
            $0.accessibilityTraits.contains(.button)
        }
        XCTAssertTrue(button, "\(id) isn't a button", file: file, line: line)
    }

    /// A touch at the end of `key`'s field, then `text` inserted there once the touch has given it the keys.
    private func enter(_ text: String, into key: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let field = AXDriver.waitForSettled(key, timeout: 3) else {
            return XCTFail("no \(key)", file: file, line: line)
        }
        let frame = field.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.maxX - 4, y: frame.midY))
        let focused = AppHarness.spin(timeout: 3) { AXDriver.textInput(key)?.isFirstResponder == true }
        guard focused, let input = AXDriver.textInput(key) as? UITextField else {
            return XCTFail("a touch on \(key) didn't focus it", file: file, line: line)
        }
        XCTAssertNotNil(KeyboardDriver.waitForShown(), "no typing keyboard", file: file, line: line)
        input.selectedTextRange = input.textRange(from: input.endOfDocument, to: input.endOfDocument)
        input.insertText(text)
    }
}
