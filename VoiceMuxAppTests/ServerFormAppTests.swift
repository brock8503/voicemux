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
        AXDriver.type("Example Server", into: "connection.name")
        AXDriver.type("127.0.0.1", into: "connection.host")
        AXDriver.type("demo", into: "connection.username")
        AXDriver.type("demo-password", into: "connection.password")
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

    private func openConnectionSetup() {
        AppHarness.launch([:])
        XCTAssertTrue(AXDriver.tap("library.empty.add-server"))
        XCTAssertNotNil(AXDriver.waitFor("connection.name", timeout: 2), "no New Server form")
        // The form focuses Name as it opens; typing waits for that, as a tap on the field does.
        AppHarness.spin(timeout: 3) { AXDriver.textInput("connection.name")?.isFirstResponder == true }
    }
}
