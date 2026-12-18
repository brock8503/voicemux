import XCTest

/// A row swiped open on Edit slides its number to the menu's leading edge; its go-to arrow and number fade out as
/// it slides, so no half of "1:" is left standing at the edge.
final class NavigationSwipeLeadingFadeUITests: VoiceMuxUITestCase {
    private let windows =
        #"[{"id":0,"index":0,"name":"editor","panes":[0]},{"id":1,"index":1,"name":"logs","panes":[1]}]"#
    private let places = #"[{"index":0,"name":"editor"},{"index":1,"name":"logs"}]"#

    func testASwipedPlaceLeavesNoPartOfItsNumberAtTheEdge() {
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = windows
        app.launchEnvironment["VOICEMUX_UI_TEST_HISTORY"] = places
        launchSeededSimulatorTerminal()
        let title = app.buttons["terminal.navigation.title"]
        XCTAssertTrue(title.waitToExist(timeout: 10))
        let onEditor = NSPredicate { _, _ in title.label.hasSuffix("editor") }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: onEditor, object: nil)], timeout: 5),
                       .completed, "not on editor: \(title.label)")
        app.buttons["terminal.navigation"].tap()
        let menu = app.descendants(matching: .any)["terminal.navigation.menu"]
        let place = app.buttons["terminal.navigation.history.logs"]
        XCTAssertTrue(place.waitToExist(timeout: 3), "no logs row")
        let edge = CGRect(x: menu.frame.minX + 2, y: place.frame.minY, width: 12, height: place.frame.height)
        place.swipeLeft()
        XCTAssertTrue(app.buttons["terminal.navigation.history.logs.edit"].waitToExist(timeout: 3), "no Edit")
        Thread.sleep(forTimeInterval: 0.5)
        let screenshot = app.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = "history-swiped"
        shot.lifetime = .keepAlways
        add(shot)
        // The number's ink is light on the menu's dark ground; faded out, none of it is left at the edge.
        let lit = LitPixels(screenshot.image).count(in: edge) { red, green, blue in min(red, green, blue) > 0.45 }
        XCTAssertEqual(lit, 0, "\(lit) light pixels in the row's first 12 pt at the menu's edge \(edge)")
    }
}

/// Counts a screenshot's pixels in a frame that match a colour test.
private struct LitPixels {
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

    func count(in frame: CGRect, matches: (CGFloat, CGFloat, CGFloat) -> Bool) -> Int {
        let left = max(0, Int(frame.minX * scale)), right = min(width, Int(frame.maxX * scale))
        let top = max(0, Int(frame.minY * scale)), bottom = min(rows, Int(frame.maxY * scale))
        var lit = 0
        for row in top..<max(top, bottom) {
            for column in left..<max(left, right) {
                let index = (row * width + column) * 4
                if matches(CGFloat(pixels[index]) / 255, CGFloat(pixels[index + 1]) / 255,
                           CGFloat(pixels[index + 2]) / 255) {
                    lit += 1
                }
            }
        }
        return lit
    }
}
