import UIKit
import XCTest
@testable import VoiceMux

/// At the largest text size, Settings' setup rows keep their sparkle beside the title, as "Run setup again" does,
/// rather than on a line of its own above it (was SettingsAccessibilitySizeLayoutUITests' sparkle test). The
/// preview caption's test is SettingsAccessibilitySizeLayoutAppTests'.
@MainActor
final class SettingsSetupRowSparkleAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testASetupRowKeepsItsSparkleBesideItsTitle() {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_THEME"] = "voicemuxLight"
        AppHarness.launch(environment, contentSize: .accessibilityExtraExtraExtraLarge)
        // Home's gear is a toolbar item, which accessibility's activation doesn't press: a real touch.
        Sched2.openSettingsFromHome()

        XCTAssertNotNil(AXDriver.waitFor("settings.setup.run-again", timeout: 5), "no Run setup again")
        guard let found = AXDriver.scroll("settings.form", untilFinds: "settings.setup.server") else {
            return XCTFail("no Set up a server row")
        }
        AXDriver.scrollToVisible(found)
        guard let server = AXDriver.waitForSettled("settings.setup.server", timeout: 3) else {
            return XCTFail("no Set up a server row")
        }
        let form = AXDriver.find("settings.form")?.accessibilityFrame ?? .zero
        XCTAssertTrue(form.contains(server.accessibilityFrame), "server row only partly visible")
        AppHarness.attachScreenshot("setup-rows-largest-text", to: self)
        // Beside the title the sparkle sits at the row's middle; on a line of its own it sits at the row's top. (The
        // row's title starts at the sparkle either way, so it can't tell.)
        let row = server.accessibilityFrame
        guard let sparkle = sparkleFrame(in: row) else {
            return XCTFail("no sparkle in Set up a server's row \(row): \(imageLayers(in: row))")
        }
        XCTAssertEqual(
            sparkle.midY, row.midY, accuracy: row.height * 0.15,
            "Set up a server's sparkle sits on a line of its own above its title: \(sparkle) in \(row)"
        )
    }

    /// The sparkle's frame on screen. It is hidden from VoiceOver, so it is looked for where it is drawn: the first
    /// image SwiftUI draws in the row (its ImageLayer, or VectorImageLayer for a symbol), the title and badge being
    /// text. Else the hidden image SwiftUI still keeps among the row's automation elements, by its symbol's name,
    /// as XCUITest lists it.
    private func sparkleFrame(in row: CGRect) -> CGRect? {
        if let layer = imageLayers(in: row).min(by: { $0.minX < $1.minX }) { return layer }
        return AXDriver.findAll(where: { $0 == "sparkles" })
            .map(\.accessibilityFrame)
            .first { row.contains($0) }
    }

    /// The frames, on screen, of the image layers drawn within `row` and smaller than half of it.
    private func imageLayers(in row: CGRect) -> [CGRect] {
        guard let window = AppHarness.root else { return [] }
        var frames: [CGRect] = []
        func walk(_ layer: CALayer) {
            guard !layer.isHidden, layer.opacity > 0 else { return }
            if String(describing: Swift.type(of: layer)).contains("ImageLayer") {
                let frame = layer.convert(layer.bounds, to: window.layer)
                if !frame.isEmpty, row.insetBy(dx: -1, dy: -1).contains(frame), frame.width < row.width / 2 {
                    frames.append(frame)
                }
            }
            layer.sublayers?.forEach(walk)
        }
        walk(window.layer)
        return frames
    }
}
