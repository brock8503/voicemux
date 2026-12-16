import XCTest

/// With Increase Contrast on, Settings draws its lines, headers and rows further from the page: a dark theme's
/// screen grows brighter overall and a light theme's darker. The setting is turned on for the app alone, by launch
/// environment, since a simulator keeps its own accessibility settings for every later run. Each screen's
/// screenshot is attached, named for the theme and the setting.
final class IncreaseContrastUITests: VoiceMuxUITestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = true
    }

    override func tearDown() {
        app.terminate()
        app.launchEnvironment["VOICEMUX_UI_TEST_CONTRAST"] = nil
        super.tearDown()
    }

    @MainActor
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
    @MainActor
    private func settingsLuminance(theme: String, high: Bool) throws -> Double {
        let tag = "\(theme)-\(high ? "on" : "off")"
        app.terminate()
        app.launchEnvironment = Self.seededServerEnvironment
        app.launchEnvironment["VOICEMUX_UI_TEST_THEME"] = theme
        app.launchEnvironment["VOICEMUX_UI_TEST_CONTRAST"] = high ? "high" : nil
        app.launch()
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitToExist(timeout: 10), "\(tag): no Settings button")
        settings.tap()
        XCTAssertTrue(app.collectionViews["settings.form"].waitToExist(timeout: 5), "\(tag): Settings didn't open")
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        let screenshot = app.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = "settings-\(tag)"
        shot.lifetime = .keepAlways
        add(shot)
        return try XCTUnwrap(Self.meanLuminance(of: screenshot.image, skippingTop: 0.15), "\(tag): unreadable shot")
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
