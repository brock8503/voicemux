import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size a server's session count on Home moves under its address, as a recent session's time
/// does, so the name and address aren't squeezed beside a trailing number (was HomeServerRowLargeTextUITests).
@MainActor
final class HomeServerRowLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheSessionCountGoesUnderTheAddressAtTheLargestTextSize() {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: .accessibilityExtraExtraExtraLarge)
        guard let row = AXDriver.waitFor("library.server.row", timeout: 10) else { return XCTFail("no server row") }
        AXDriver.scrollToVisible(row)
        guard AXDriver.waitForSettled("library.server.row", timeout: 3) != nil else { return XCTFail("moved") }
        // The count comes with the first list and grows the row by a line at this size, so the row and its texts
        // are read again at each look, from the row's own elements.
        func inRow(_ matches: (String) -> Bool) -> NSObject? {
            guard let row = AXDriver.find("library.server.row") else { return nil }
            return AXDriver.elements(inside: row).first { matches($0.accessibilityLabel ?? "") }
        }
        func rowLabels() -> [String] { AXDriver.find("library.server.row").map(AXDriver.labels(inside:)) ?? [] }
        var count: NSObject?
        AppHarness.spin(timeout: 5) { count = inRow { $0.hasPrefix("1 session") }; return count != nil }
        guard let count else { return XCTFail("no session count: \(rowLabels())") }
        guard let address = inRow({ $0 == "tester@example.com" }) else {
            return XCTFail("no address: \(rowLabels())")
        }
        AppHarness.attachScreenshot("server-row-xxxl", to: self)
        XCTAssertGreaterThanOrEqual(
            count.accessibilityFrame.minY, address.accessibilityFrame.maxY - 1,
            "the count isn't under the address: \(count.accessibilityFrame) \(address.accessibilityFrame)"
        )
    }
}
