import UIKit
import XCTest
@testable import VoiceMux

/// Edit Session shows the session's server as a summary row. At the largest text size its name wraps instead of
/// being cut to "UI Test Serv..."; at the standard size it stays on one line (was
/// EditSessionServerRowLargeTextUITests).
@MainActor
final class EditSessionServerRowLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheServerRowWrapsAtTheLargestTextSize() {
        guard let standard = serverRowFrame(size: .large) else { return }
        AppHarness.tearDown()
        guard let largest = serverRowFrame(size: .accessibilityExtraExtraExtraLarge) else { return }
        XCTAssertLessThan(standard.height, 80, "the row grew at the standard size: \(standard)")
        // With the name cut to one line the row is about 118 pt tall at this size; wrapped, it takes a second line.
        XCTAssertGreaterThan(largest.height, 150, "the server's name stayed one line at the largest size: \(largest)")
        let windowMaxX = AppHarness.root?.bounds.maxX ?? 0
        XCTAssertLessThanOrEqual(largest.maxX, windowMaxX + 1, "the row ran off the window")
    }

    /// The Edit Session server row's frame at `size`, opened from Home's recent session by its swipe's Edit.
    private func serverRowFrame(size: UIContentSizeCategory) -> CGRect? {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: size)
        XCTAssertNotNil(AXDriver.waitForSettled("library.session.resume", timeout: 10), "no session row")
        // A part swipe shows the row's actions; Edit is a button, touched as a finger would.
        XCTAssertTrue(TouchDriver.swipe("library.session.resume", from: 0.9, to: 0.4))
        guard let edit = AXDriver.waitForSettled("Edit", timeout: 3) else {
            XCTFail("no Edit action at \(size.rawValue)")
            return nil
        }
        XCTAssertTrue(edit.accessibilityTraits.contains(.button), "Edit isn't a button")
        XCTAssertTrue(TouchDriver.tap("Edit"))
        guard AXDriver.navigationBar("Edit Session", timeout: 5) != nil else {
            XCTFail("Edit Session didn't open at \(size.rawValue)")
            return nil
        }
        AppHarness.waitForTransitions()
        XCTAssertNotNil(AXDriver.waitForSettled("connection.session", timeout: 5), "no session name field")
        XCTAssertTrue(AXDriver.textInput("connection.session") is UITextField, "the session name isn't a text field")
        // The row combines its name and address into one text. Home's server row, under the sheet, reads the same,
        // so only the sheet's own elements are searched, and the row must be the one text there that matches.
        var row: NSObject?
        var frames: [CGRect] = []
        let settled = AppHarness.spin(timeout: 5) {
            let rows = self.sheetElements().filter {
                let label = $0.accessibilityLabel ?? ""
                return label.contains("UI Test Server") && label.contains("tester@example.com")
            }
            guard rows.count == 1 else { return false }
            row = rows[0]
            frames.append(rows[0].accessibilityFrame)
            return frames.count >= 2 && frames[frames.count - 1] == frames[frames.count - 2]
        }
        guard settled, let row, let frame = frames.last else {
            XCTFail("no single, settled server row in the sheet at \(size.rawValue)")
            return nil
        }
        XCTAssertTrue(row.accessibilityTraits.contains(.staticText), "the server row isn't a text")
        AppHarness.attachScreenshot("edit-session-server-\(size.rawValue)", to: self)
        return frame
    }

    /// The labelled elements of the sheet presented over Home, the topmost presented controller's view.
    private func sheetElements() -> [NSObject] {
        var controller = AppHarness.root?.rootViewController
        while let next = controller?.presentedViewController { controller = next }
        guard let sheet = controller, sheet !== AppHarness.root?.rootViewController else { return [] }
        return AXDriver.elements(inside: sheet.view)
    }
}
