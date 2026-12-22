import UIKit
import XCTest
@testable import VoiceMux

/// The pane while tmux takes the client's size late (was RedrawSmoothnessUITests'): the window held at tmux's own size,
/// or only its rows, and the pane still drawing its text. They read the screen's pixels the UI tests read, in process.
@MainActor
final class RedrawLateClientSizeAppTests: XCTestCase {
    private typealias Probe = RedrawAppProbe

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// tmux holds the window at its own size and takes the client's tall size late, after the pane has drawn: the
    /// pane goes on drawing its text, before the late size and after it.
    func testAWindowTakingTheClientsSizeLateStaysDrawn() throws {
        try checkLateSize(rowsOnly: false)
    }

    /// The same with only the rows held: the width follows the client at once, the height late. The pane draws its
    /// text throughout.
    func testAWindowHoldingOnlyItsRowsStaysDrawn() throws {
        try checkLateSize(rowsOnly: true)
    }

    private func checkLateSize(rowsOnly: Bool) throws {
        // Forty lines fit in the held 44 rows. Waiting for history (maxRow > 0) can consume the whole hold.
        let mark = Probe.mark()
        AppHarness.launchSeededSimulatorTerminal([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0],"zoomed":false}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "8",
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY": rowsOnly ? "1" : "0",
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "40"
        ])
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        XCTAssertNotNil(AXDriver.waitFor("terminal.screen", timeout: 10))
        AppHarness.spin(timeout: 3)
        XCTAssertNotNil(AXDriver.find("terminal.log.events"))
        let sent = try XCTUnwrap(Probe.events(since: mark).last { $0.name == "clientSize.sent" })
        let cols = try XCTUnwrap(sent["cols"])
        let rows = try XCTUnwrap(sent["rows"].flatMap(Int.init))
        XCTAssertGreaterThan(rows, 44)
        XCTAssertNotEqual(cols, "83", "the two width modes must be distinguishable")
        let held = rowsOnly ? "\(cols)x44" : "83x44"
        let resized = "\(cols)x\(rows)"
        let first = rowsOnly ? "while the rows are held" : "before the late size"
        let after = rowsOnly ? "after the late rows" : "after the late size"
        try assertPaneDrawn(first, cells: held, since: mark)
        AppHarness.spin(timeout: 7)
        try assertPaneDrawn(after, cells: resized, since: mark)
        AppHarness.spin(timeout: 3)
        try assertPaneDrawn("3 s \(after)", cells: resized, since: mark)
    }

    // MARK: Helpers

    /// The pane shows text: bright pixels make up more than 0.5% of its text area, as the screen draws it. A blank
    /// pane has none.
    private func assertPaneDrawn(_ when: String, cells: String, since mark: Int) throws {
        let frame = try XCTUnwrap(AXDriver.find("terminal.screen")?.accessibilityFrame, "\(when): no terminal")
        // Bracket the capture: the delayed layout must not change while screenshot() spins the run loop.
        func paneSize() -> String? {
            Probe.events(since: mark).last { $0.name == "pane.resized" && $0["pane"] == "0" }?["tmux_cells"]
        }
        XCTAssertEqual(paneSize(), cells, "\(when): wrong phase before capture")
        let shot = try XCTUnwrap(AppHarness.screenshot(), "\(when): no screenshot")
        XCTAssertEqual(paneSize(), cells, "\(when): wrong phase after capture")
        let pane = try XCTUnwrap(ScreenshotPixels(shot, region: frame), "\(when): the terminal can't be read")
        let shown = XCTAttachment(image: pane.image)
        shown.name = when
        shown.lifetime = .keepAlways
        add(shown)
        let ink = try XCTUnwrap(Self.inkFraction(pane.image), "no pixels in the screenshot")
        let rows = try XCTUnwrap(Probe.rows(), "\(when): missing or malformed pane rows")
        XCTAssertGreaterThan(rows.filledRows, 0, "\(when): the model has no text")
        let document = Probe.document()
        XCTAssertNotNil(document["contentHeight"], "\(when): missing pane geometry")
        XCTAssertGreaterThan(ink, 0.005, "\(when): the pane drew nothing (ink \(ink)); its rows: \(rows) \(document)")
    }

    /// The share of bright pixels (any channel over 120 of 255) in `image`'s text area: its left 60%, from 15% to 55%
    /// of its height.
    private static func inkFraction(_ image: UIImage) -> Double? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var bright = 0, total = 0
        for row in Int(Double(height) * 0.15)..<Int(Double(height) * 0.55) {
            for column in 0..<Int(Double(width) * 0.6) {
                let offset = (row * width + column) * 4
                total += 1
                if max(pixels[offset], pixels[offset + 1], pixels[offset + 2]) > 120 { bright += 1 }
            }
        }
        return total > 0 ? Double(bright) / Double(total) : nil
    }
}
