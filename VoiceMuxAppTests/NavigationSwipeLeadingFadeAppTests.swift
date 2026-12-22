import UIKit
import XCTest
@testable import VoiceMux

/// A row swiped open on Edit slides its number to the menu's leading edge; its go-to arrow and number fade out as
/// it slides, so no half of "1:" is left standing at the edge (was NavigationSwipeLeadingFadeUITests). The window
/// is drawn in process and its pixels counted.
@MainActor
final class NavigationSwipeLeadingFadeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testASwipedPlaceLeavesNoPartOfItsNumberAtTheEdge() {
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS":
                #"[{"id":0,"index":0,"name":"editor","panes":[0]},{"id":1,"index":1,"name":"logs","panes":[1]}]"#,
            "VOICEMUX_UI_TEST_HISTORY": #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"}]"#
        ])
        Sched2.button("terminal.navigation.title", timeout: 10)
        let onEditor = AppHarness.spin(timeout: 5) {
            AXDriver.find("terminal.navigation.title")
                .flatMap { Sched2.isButton($0) ? $0.accessibilityLabel : nil }?
                .hasSuffix("editor") ?? false
        }
        XCTAssertTrue(onEditor, "not on editor")
        openTheMenu()
        Sched2.button("terminal.navigation.history.logs", timeout: 3)
        guard let place = AXDriver.waitForSettled("terminal.navigation.history.logs", timeout: 3)?.accessibilityFrame,
              let menu = AXDriver.waitForSettled("terminal.navigation.menu", timeout: 3)?.accessibilityFrame else {
            return XCTFail("no logs row")
        }
        let edge = CGRect(x: menu.minX + 2, y: place.minY, width: 12, height: place.height)
        XCTAssertTrue(TouchDriver.swipe("terminal.navigation.history.logs", from: 0.9, to: 0.5))
        XCTAssertNotNil(Sched2.button("terminal.navigation.history.logs.edit", timeout: 3), "no Edit")
        // The row has slid open (its Edit and the row both hold still), so its number's fade has run its course.
        let edit = AXDriver.waitForSettled("terminal.navigation.history.logs.edit", timeout: 3)
        XCTAssertNotNil(edit, "Edit kept moving")
        XCTAssertNotNil(AXDriver.waitForSettled("terminal.navigation.history.logs", timeout: 3), "the row kept moving")
        guard let image = AppHarness.screenshot() else { return XCTFail("no screenshot") }
        let shot = XCTAttachment(image: image)
        shot.name = "history-swiped"
        shot.lifetime = .keepAlways
        add(shot)
        // The number's ink is light on the menu's dark ground; faded out, none of it is left at the edge.
        let lit = Self.litPixels(in: image, frame: edge) { red, green, blue in min(red, green, blue) > 0.45 }
        XCTAssertEqual(lit, 0, "\(lit) light pixels in the row's first 12 pt at the menu's edge \(edge)")
    }

    /// Opens the navigation menu with the navigation button, touched at the trailing end of its row as the UI tests'
    /// goHomeThroughMenu does: while a session opens the button's frame can span the whole top row.
    private func openTheMenu() {
        guard Sched2.button("terminal.navigation", timeout: 5) != nil,
              let frame = AXDriver.waitForSettled("terminal.navigation", timeout: 5)?.accessibilityFrame else {
            return XCTFail("no navigation button")
        }
        AppHarness.waitForTransitions()
        TouchDriver.tap(at: CGPoint(x: frame.maxX - frame.height / 2, y: frame.midY))
    }

    /// The image's pixels in `frame` (points) whose colour `matches`.
    private static func litPixels(
        in image: UIImage, frame: CGRect, matches: (CGFloat, CGFloat, CGFloat) -> Bool
    ) -> Int {
        guard let cgImage = image.cgImage else { return -1 }
        let width = cgImage.width, rows = cgImage.height, scale = image.scale
        var pixels = [UInt8](repeating: 0, count: width * rows * 4)
        // The context draws into the array only while its buffer pointer is valid, inside withUnsafeMutableBytes.
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: rows))
            return true
        }
        guard drew else { return -1 }
        let left = max(0, Int(frame.minX * scale)), right = min(width, Int(frame.maxX * scale))
        let top = max(0, Int(frame.minY * scale)), bottom = min(rows, Int(frame.maxY * scale))
        guard top < bottom, left < right else { return -1 }
        var lit = 0
        for row in top..<bottom {
            for column in left..<right {
                let index = (row * width + column) * 4
                let red = CGFloat(pixels[index]) / 255, green = CGFloat(pixels[index + 1]) / 255
                if matches(red, green, CGFloat(pixels[index + 2]) / 255) { lit += 1 }
            }
        }
        return lit
    }
}
