import UIKit
import XCTest
@testable import VoiceMux

/// With Increase Contrast on, Settings draws its lines, headers and rows further from the page: a dark theme's
/// screen grows brighter overall and a light theme's darker. The setting is turned on for the app's window alone,
/// as `VOICEMUX_UI_TEST_CONTRAST=high` turns it on for the app's scene under XCUITest (the launch environment's
/// hook runs once, as the scene connects, before any in-process test). Each screen's still is attached, named for
/// the theme and the setting. (IncreaseContrastUITests, moved in process.)
@MainActor
final class IncreaseContrastAppTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testSettingsStandsFurtherFromThePageWithIncreaseContrastOn() throws {
        for theme in ["dracula", "voicemuxLight"] {
            let without = try settingsLuminance(theme: theme, high: false)
            let with = try settingsLuminance(theme: theme, high: true)
            let change = "\(without) off, \(with) on"
            if theme == "dracula" {
                XCTAssertGreaterThan(with, without + 0.002, "\(theme): Settings didn't brighten: \(change)")
            } else {
                XCTAssertLessThan(with, without - 0.002, "\(theme): Settings didn't darken: \(change)")
            }
        }
    }

    /// The mean luminance, 0 to 1, of Settings below its bar, in `theme` with the setting off or on.
    private func settingsLuminance(theme: String, high: Bool) throws -> Double {
        let tag = "\(theme)-\(high ? "on" : "off")"
        AppHarness.launch(AppHarness.seededServerEnvironment.merging(["VOICEMUX_UI_TEST_THEME": theme]) { $1 })
        // End each of the four launches even if a screenshot or lookup throws. Never change the scene or device.
        defer { AppHarness.tearDown() }
        let window = try XCTUnwrap(AppHarness.root)
        window.traitOverrides.accessibilityContrast = high ? .high : .normal
        defer { window.traitOverrides.remove(UITraitAccessibilityContrast.self) }
        Sched2.openSettingsFromHome()
        AppHarness.spin(timeout: 1.0)
        let form = try XCTUnwrap(AXDriver.find("settings.form"), "\(tag): Settings didn't open")
        let list = try XCTUnwrap(visibleCollection(for: form, in: window), "\(tag): Settings collection is covered")
        XCTAssertEqual(list.traitCollection.accessibilityContrast, high ? .high : .normal, "\(tag): wrong contrast")
        let screenshot = try XCTUnwrap(AppHarness.screenshot(), "\(tag): no still")
        let shot = XCTAttachment(image: screenshot)
        shot.name = "settings-\(tag)"
        shot.lifetime = .keepAlways
        add(shot)
        return try XCTUnwrap(Self.meanLuminance(of: screenshot, skippingTop: 0.15), "\(tag): unreadable shot")
    }

    /// A sheet covering Settings must not supply the measured pixels. Check the collection reached at the form's
    /// center, since the accessibility identifier can live on a SwiftUI wrapper instead of the collection itself.
    private func visibleCollection(for form: NSObject, in window: UIWindow) -> UICollectionView? {
        let frame = form.accessibilityFrame
        let point = CGPoint(x: frame.midX, y: frame.midY)
        for candidate in AppHarness.touchableWindows {
            guard let hit = candidate.hitTest(candidate.convert(point, from: nil), with: nil) else { continue }
            guard candidate === window else { return nil }
            var view: UIView? = hit
            while let current = view {
                if let list = current as? UICollectionView {
                    let bounds = list.convert(list.bounds, to: nil)
                    return bounds.insetBy(dx: -1, dy: -1).contains(frame) ? list : nil
                }
                view = current.superview
            }
            return nil
        }
        return nil
    }

    /// The mean of each pixel's Rec. 709 luma, leaving out the top `fraction` (the status bar and the nav bar).
    private static func meanLuminance(of image: UIImage, skippingTop fraction: CGFloat) -> Double? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let firstRow = Int(CGFloat(height) * fraction)
        var total = 0.0
        for row in firstRow..<height {
            for column in 0..<width {
                let index = (row * width + column) * 4
                total += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                    + 0.0722 * Double(pixels[index + 2])
            }
        }
        return total / Double((height - firstRow) * width) / 255
    }
}
