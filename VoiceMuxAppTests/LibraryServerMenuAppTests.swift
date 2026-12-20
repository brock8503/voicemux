import XCTest
@testable import VoiceMux

/// A server row's long press offers its actions, and Delete Server asks first: Cancel keeps the server. The
/// menu's items and the alert's buttons take a touch, not accessibility's activation, in process.
@MainActor
final class LibraryServerMenuAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testServerRowLongPressOffersItsActionsAndDeleteAsksFirst() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertNotNil(AXDriver.waitForSettled("library.server.row", timeout: 5), "no server row")
        XCTAssertTrue(TouchDriver.longPress("library.server.row"))
        guard AXDriver.waitForSettled("Delete Server", timeout: 3) != nil else {
            return XCTFail("the long press didn't open the server's menu")
        }
        for item in ["New Session", "Resume Latest", "Edit Server"] {
            XCTAssertNotNil(AXDriver.find(item), "the server's menu has no \(item)")
        }

        XCTAssertTrue(TouchDriver.tap("Delete Server"))
        guard AXDriver.waitForSettled("Cancel", timeout: 3) != nil else {
            return XCTFail("Delete Server should ask first.")
        }
        XCTAssertNotNil(AXDriver.find("library.server.row"), "The server should stay until the deletion is confirmed.")
        XCTAssertTrue(TouchDriver.tap("Cancel"))
        XCTAssertTrue(AXDriver.waitForAbsence("Cancel", timeout: 3), "Cancel didn't close the alert")
        // The row goes with an animation after a deletion, so watch it for a while rather than see it once.
        XCTAssertFalse(AXDriver.waitForAbsence("library.server.row", timeout: 2), "Cancelling should keep the server.")
    }
}
