import UIKit
import XCTest
@testable import VoiceMux

/// Terminals stay alive behind Home. Home draws its colours from the default terminal theme (dark by default), not
/// from the system appearance, so it stays dark under a light system (was VoiceMuxAppUITests'
/// testHomeFollowsTheDefaultThemeNotTheSystemAppearance). The light system is the scene's trait override, which every
/// window inherits as it would the device's appearance; the app's own `preferredColorScheme` still wins over it.
@MainActor
final class ThemeAppearanceAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run {
            Self.scene?.traitOverrides.remove(UITraitUserInterfaceStyle.self)
            AppHarness.tearDown()
        }
    }

    func testHomeFollowsTheDefaultThemeNotTheSystemAppearance() throws {
        let scene = try XCTUnwrap(Self.scene, "no window scene")
        scene.traitOverrides.userInterfaceStyle = .light
        let light = AppHarness.spin(timeout: 1) { scene.traitCollection.userInterfaceStyle == .light }
        XCTAssertTrue(light, "the system appearance didn't turn light")
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_INPUT_READY"] = "1"
        AppHarness.launch(environment)
        XCTAssertTrue(touch("library.session.resume", timeout: 15), "no resume row")
        _ = Sched2.button("terminal.toolbar-key.0", timeout: 15)
        XCTAssertNotNil(AXDriver.waitFor("terminal.input.ready", timeout: 10), "terminal input never got ready")
        AppHarness.spin(timeout: 0.5)
        let terminal = try XCTUnwrap(AppHarness.screenshot(), "no screenshot of the terminal")
        AppHarness.attachScreenshot("terminal-light-system", to: self)
        XCTAssertLessThan(Self.averageLuminance(terminal) ?? 1, 0.5, "The terminal should show its default dark theme.")

        let navigation = try XCTUnwrap(Sched2.button("terminal.navigation", timeout: 5))
        let frame = navigation.accessibilityFrame
        TouchDriver.tap(at: CGPoint(x: frame.maxX - frame.height / 2, y: frame.midY))
        _ = Sched2.button("terminal.navigation.home")
        XCTAssertTrue(touch("terminal.navigation.home", timeout: 3), "no Home button")
        XCTAssertNotNil(AXDriver.waitFor("library.list", timeout: 5), "Home didn't open")
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "no Settings button on Home")
        XCTAssertTrue(Sched2.hasTrait("library.settings", .button), "Settings isn't a button")
        AppHarness.waitForTransitions()
        AppHarness.spin(timeout: 0.5)
        let home = try XCTUnwrap(AppHarness.screenshot(), "no screenshot of Home")
        AppHarness.attachScreenshot("home-light-system", to: self)
        XCTAssertLessThan(
            Self.averageLuminance(home) ?? 1, 0.5,
            "Home should follow the default dark theme, not the light system appearance."
        )
    }

    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// The image's mean relative luminance (Rec. 709), 0 black to 1 white, as the UI test's `averageLuminance`.
    private static func averageLuminance(_ image: UIImage) -> Double? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0 else { return nil }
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
        var total = 0.0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            total += 0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1])
                + 0.0722 * Double(pixels[offset + 2])
        }
        return total / Double(width * height) / 255
    }

    /// A finger on `key`'s element, once it has settled and nothing is moving.
    private func touch(_ key: String, timeout: TimeInterval = 5) -> Bool {
        AppHarness.waitForTransitions()
        guard let element = AXDriver.waitForSettled(key, timeout: timeout) else { return false }
        if !AXDriver.isHittable(element) { AXDriver.scrollToVisible(element) }
        guard AXDriver.waitForSettled(key, timeout: 2) != nil else { return false }
        return TouchDriver.tap(key)
    }
}
