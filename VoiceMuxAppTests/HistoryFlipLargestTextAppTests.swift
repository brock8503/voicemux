import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size, History's Flip reads as large as the places above it, and its row grows to hold it.
@MainActor
final class HistoryFlipLargestTextAppTests: XCTestCase {
    private let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0]},{"id":1,"index":1,"name":"logs","panes":[1]}]"#
    private let places = #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"}]"#

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testFlipGrowsWithTheTextSize() {
        AppHarness.launchSeededSimulatorTerminal(
            ["VOICEMUX_UI_TEST_TMUX_WINDOWS": windows, "VOICEMUX_UI_TEST_HISTORY": places],
            contentSize: .accessibilityExtraExtraExtraLarge
        )
        XCTAssertTrue(
            AppHarness.spin(timeout: 5) {
                AXDriver.find("terminal.navigation.title")?.accessibilityLabel?.hasSuffix("editor") ?? false
            },
            "not on editor: \(AXDriver.find("terminal.navigation.title")?.accessibilityLabel ?? "no title")"
        )
        XCTAssertTrue(AXDriver.tap("terminal.navigation"))
        guard let flip = AXDriver.waitForSettled("terminal.navigation.flip", timeout: 3) else {
            return XCTFail("no Flip")
        }
        guard let place = AXDriver.waitForSettled("terminal.navigation.history.logs", timeout: 3) else {
            return XCTFail("no logs row")
        }
        guard let screenshot = AppHarness.screenshot() else { return XCTFail("no screenshot") }
        let shot = XCTAttachment(image: screenshot)
        shot.name = "history-flip-largest-text"
        shot.lifetime = .keepAlways
        add(shot)
        // The place's name and session, with the gap between them, are drawn light; Flip's arrow and word in the
        // tint. Flip as large as the name takes over a third of their height (0.40); held at 17 pt, under a fifth.
        let ink = DrawnInk(screenshot)
        let flipFrame = flip.accessibilityFrame, placeFrame = place.accessibilityFrame
        let flipInk = ink.height(in: flipFrame) { _, green, blue in blue > 0.6 && blue - green > 0.2 }
        let placeInk = ink.height(in: placeFrame) { red, green, blue in min(red, green, blue) > 0.45 }
        XCTAssertGreaterThan(flipInk, placeInk / 3,
                             "Flip's ink is \(flipInk) pt tall, the place's two lines \(placeInk) pt")
        XCTAssertLessThan(flipInk, flipFrame.height, "Flip's ink \(flipInk) pt overflows its row \(flipFrame)")
    }
}

/// The drawn window's pixels, to measure how tall what is drawn in a frame is (HistoryFlipLargestTextUITests' own).
private struct DrawnInk {
    private let pixels: [UInt8]
    private let width: Int
    private let rows: Int
    private let scale: CGFloat

    init(_ image: UIImage) {
        let cgImage = image.cgImage
        width = cgImage?.width ?? 0
        rows = cgImage?.height ?? 0
        scale = image.scale
        var buffer = [UInt8](repeating: 0, count: width * rows * 4)
        if let cgImage, let context = CGContext(
            data: &buffer, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: rows))
        }
        pixels = buffer
    }

    /// The points from the first pixel row in `frame` holding a pixel that `matches` to the last such row.
    func height(in frame: CGRect, matches: (CGFloat, CGFloat, CGFloat) -> Bool) -> CGFloat {
        let left = max(0, Int(frame.minX * scale)), right = min(width, Int(frame.maxX * scale))
        let top = max(0, Int(frame.minY * scale)), bottom = min(rows, Int(frame.maxY * scale))
        var inked: [Int] = []
        for row in top..<max(top, bottom) where (left..<max(left, right)).contains(where: { column in
            let index = (row * width + column) * 4
            return matches(CGFloat(pixels[index]) / 255, CGFloat(pixels[index + 1]) / 255,
                           CGFloat(pixels[index + 2]) / 255)
        }) {
            inked.append(row)
        }
        guard let first = inked.first, let last = inked.last else { return 0 }
        return CGFloat(last - first + 1) / scale
    }
}
