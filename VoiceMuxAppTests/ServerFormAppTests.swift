import UIKit
import XCTest
@testable import VoiceMux

/// The new server form: where its focus starts, what VoiceOver calls its fields, and Return on the last field
/// (was VoiceMuxAppUITests' form screen tests).
@MainActor
final class ServerFormAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testNewServerFormFocusesName() {
        openConnectionSetup()
        let focused = AppHarness.spin(timeout: 3) { AXDriver.textInput("connection.name")?.isFirstResponder == true }
        XCTAssertTrue(focused, "New Server opened without Name focused")
    }

    func testServerFormFieldsAreNamedForVoiceOver() {
        openConnectionSetup()
        XCTAssertEqual(AXDriver.find("connection.name")?.accessibilityLabel, "Name")
        XCTAssertEqual(AXDriver.find("connection.host")?.accessibilityLabel, "IP or Hostname")
        XCTAssertEqual(AXDriver.find("connection.port")?.accessibilityLabel, "Port")
        XCTAssertEqual(AXDriver.find("connection.username")?.accessibilityLabel, "User")
        XCTAssertEqual(AXDriver.find("connection.password")?.accessibilityLabel, "Password")
    }

    func testReturnOnPasswordSavesServer() {
        openConnectionSetup()
        fillConnectionForm()
        let enabled = AppHarness.spin(timeout: 5) {
            AXDriver.find("connection.save").map(AXDriver.isEnabled) == true
        }
        XCTAssertTrue(enabled, "Save never enabled")

        AXDriver.type("\n", into: "connection.password")
        XCTAssertNotNil(
            AXDriver.waitFor("library.server.detail", timeout: 5), "Return on the password should save the server."
        )
    }

    /// While Add is disabled, the form says what it still needs, and the line goes once it has it all.
    func testServerFormSaysWhatItStillNeeds() {
        openConnectionSetup()
        guard let footer = AXDriver.waitFor("connection.server.footer", timeout: 5) else { return XCTFail("no line") }
        XCTAssertEqual(footer.accessibilityLabel, "Enter a name, a host, a user and a password.")
        XCTAssertEqual((AXDriver.textInput("connection.host") as? UITextField)?.placeholder, "Required")

        AXDriver.type("Example Server", into: "connection.name")
        AXDriver.type("127.0.0.1", into: "connection.host")
        let needsUser = AppHarness.spin(timeout: 3) {
            AXDriver.find("connection.server.footer")?.accessibilityLabel == "Enter a user and a password."
        }
        let read = AXDriver.find("connection.server.footer")?.accessibilityLabel
        XCTAssertTrue(needsUser, "read \(String(describing: read))")

        AXDriver.type("demo", into: "connection.username")
        AXDriver.type("demo-password", into: "connection.password")
        let gone = AXDriver.waitForAbsence("connection.server.footer", timeout: 3)
        XCTAssertTrue(gone, "the line stayed once the form could be added")
    }

    func testTailscaleAuthenticationIsExplicitAndHidesPassword() {
        openConnectionSetup()
        XCTAssertTrue(AXDriver.tap("Tailscale SSH"))
        XCTAssertNotNil(AXDriver.waitFor("connection.authentication.tailscale-info", timeout: 2), "no Tailscale row")
        XCTAssertTrue(AXDriver.waitForAbsence("connection.password", timeout: 2), "the password field stayed")
        AppHarness.attachScreenshot("tailscale-authentication-explicit", to: self)
    }

    /// A path that isn't absolute says so as it is typed, keeps Add disabled and keeps Advanced open, also while it
    /// is corrected through empty; Clear empties it to Automatic.
    func testInvalidTmuxPathKeepsAdvancedOpen() {
        openConnectionSetup()
        fillConnectionForm()
        let path = "connection.tmux-executable"
        let problem = "Enter an absolute path beginning with /."
        XCTAssertTrue(AXDriver.tap("Advanced"))
        XCTAssertNotNil(AXDriver.waitFor(path, timeout: 2), "Advanced didn't open")
        typeAndConfirm("~/bin/tmux", into: path)
        XCTAssertNotNil(AXDriver.waitFor(problem, timeout: 2), "The path's problem should show as it is typed.")
        XCTAssertFalse(saveIsEnabled)

        AXDriver.tap("Advanced")
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(AXDriver.find(path), "Advanced should stay open while the path is invalid.")
        XCTAssertNotNil(AXDriver.find(problem))

        // Correcting the path keeps Advanced open, also while it is briefly empty. Clear empties it to Automatic.
        let input = AXDriver.focus(path)
        let clear = "connection.tmux-executable.clear"
        let shown = AXDriver.waitFor(clear, timeout: 2) != nil && input?.isFirstResponder == true
        XCTAssertTrue(shown, "A filled, focused path should offer its clear button.")
        AXDriver.tap(clear)
        let emptied = AppHarness.spin(timeout: 2) {
            ["", "Automatic"].contains(AXDriver.find(path)?.accessibilityValue ?? "")
        }
        XCTAssertTrue(emptied, "Clear should empty the path.")
        XCTAssertNil(AXDriver.find(clear), "An empty path has nothing to clear.")
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(AXDriver.find(path), "Advanced closed while the path was being corrected.")
        typeAndConfirm("/usr/local/bin/tmux", into: path)
        XCTAssertNil(AXDriver.find(problem))
        XCTAssertTrue(saveIsEnabled)
    }

    private var saveIsEnabled: Bool {
        AXDriver.find("connection.save").map(AXDriver.isEnabled) == true
    }

    private func fillConnectionForm() {
        AXDriver.type("Example Server", into: "connection.name")
        AXDriver.type("127.0.0.1", into: "connection.host")
        AXDriver.type("demo", into: "connection.username")
        AXDriver.type("demo-password", into: "connection.password")
    }

    /// Types `text` and waits for the field to read it back, as `typeTextAndConfirm` does.
    private func typeAndConfirm(_ text: String, into key: String) {
        AXDriver.type(text, into: key)
        let applied = AppHarness.spin(timeout: 5) { AXDriver.find(key)?.accessibilityValue == text }
        XCTAssertTrue(applied, "\(key) reads \(String(describing: AXDriver.find(key)?.accessibilityValue))")
    }

    private func openConnectionSetup() {
        AppHarness.launch([:])
        XCTAssertTrue(AXDriver.tap("library.empty.add-server"))
        XCTAssertNotNil(AXDriver.waitFor("connection.name", timeout: 2), "no New Server form")
        // The form focuses Name as it opens; typing waits for that, as a tap on the field does.
        AppHarness.spin(timeout: 3) { AXDriver.textInput("connection.name")?.isFirstResponder == true }
    }
}
