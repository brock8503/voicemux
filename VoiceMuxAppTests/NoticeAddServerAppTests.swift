import UIKit
import XCTest
@testable import VoiceMux

/// A failed Add Server check explains the failure over the kept form. Editing the host clears the notice.
@MainActor
final class NoticeAddServerAppTests: XCTestCase {
    private let host = "connection.host"
    private let address = "127.0.0.1"
    private let title = "connection.notice.title"

    func testAFailedAddServerShowsANoticeOverTheKeptForm() throws {
        KeyboardAppProbe.install()
        for theme in ["dracula", "voicemuxLight"] {
            AppHarness.launch([
                "VOICEMUX_UI_TEST_THEME": theme,
                "VOICEMUX_UI_TEST_SETUP_SERVER_CHECK": "authentication"
            ])
            defer {
                AppHarness.root?.endEditing(true)
                XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 3), "keyboard still up at teardown")
                AppHarness.tearDown()
            }
            try submitServer()
            try checkNotice(theme: theme)

            let field = try touchedField(host)
            let before = field.text
            XCTAssertTrue(before == address, "the host changed before the edit")
            field.insertText("1")
            XCTAssertTrue(field.text != nil && field.text != before, "the touch didn't edit the host")
            XCTAssertTrue(AXDriver.waitForAbsence(title, timeout: 3), "\(theme): the notice stayed after an edit")
        }
    }

    private func submitServer() throws {
        let add = "library.empty.add-server"
        _ = try XCTUnwrap(AXDriver.waitForSettled(add, timeout: 5), "no Add Server")
        XCTAssertTrue(Sched2.hasTrait(add, .button))
        XCTAssertTrue(TouchDriver.tap(add))
        _ = try XCTUnwrap(AXDriver.waitFor("connection.name", timeout: 3), "no form")
        let fields = [("connection.name", "Studio"), (host, address), ("connection.username", "demo"),
                      ("connection.password", "secret")]
        for (key, text) in fields {
            let field = try touchedField(key)
            for character in text {
                field.insertText(String(character))
                AppHarness.spin(timeout: 0.05)
            }
            XCTAssertTrue(field.text == text, "\(key) didn't take the typing")
        }
        XCTAssertTrue(Sched2.hasTrait("connection.save", .button))
        XCTAssertTrue(TouchDriver.tap("connection.save"))
    }

    /// Never set focus or the selection. Reject a role mismatch before typing into a secure field.
    private func touchedField(_ key: String) throws -> UITextField {
        let focused = Sched2.tapToFocus(key)
        _ = try XCTUnwrap(KeyboardDriver.waitForShown(timeout: 3))
        let field = try XCTUnwrap(AXDriver.textInput(key) as? UITextField, "missing text field")
        let correctRole = field.isSecureTextEntry == (key == "connection.password")
        let ready = focused && KeyboardAppProbe.isUp && field.isFirstResponder && correctRole
        return try XCTUnwrap(ready ? field : nil, "\(key) has the wrong role or doesn't own the keyboard")
    }

    private func checkNotice(theme: String) throws {
        let notice = try XCTUnwrap(AXDriver.waitFor(title, timeout: 10), "\(theme): no notice")
        XCTAssertTrue(notice.accessibilityLabel == "Couldn’t add the server", "wrong notice title")
        let line = AXDriver.find("connection.notice.line")?.accessibilityLabel
        XCTAssertTrue(line?.contains("Check the user and the password or key") == true, "wrong notice explanation")
        XCTAssertNil(AXDriver.alert(timeout: 0), "an alert showed too")
        XCTAssertTrue(AXDriver.find(host)?.accessibilityValue == address, "the form wasn't kept")
        // Preserve the UI test's 0.6 s before each photo: screenshot() spins for the final 0.3 s.
        AppHarness.spin(timeout: 0.3)
        let image = try XCTUnwrap(AppHarness.screenshot(), "missing notice screenshot")
        let photo = XCTAttachment(image: image)
        photo.name = "add-server-failed-\(theme)"
        photo.lifetime = .keepAlways
        add(photo)
    }
}
