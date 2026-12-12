import CoreGraphics
import XCTest

extension XCTestCase {
    /// The share (0...1) of pixels in `strip` that differ between two screenshots of the app, for "what is drawn here
    /// moved" checks that don't depend on the colours a server's theme paints. `strip` is in the app's points, read
    /// against `appFrame`; colours within 12 of each other on every channel count as the same, so anti-aliasing and
    /// compression noise don't count. Nil when either screenshot can't be read.
    func changedShare(
        from before: XCUIScreenshot, to after: XCUIScreenshot, in strip: CGRect, appFrame: CGRect
    ) -> Double? {
        guard let first = before.image.cgImage, let second = after.image.cgImage,
              first.width == second.width, first.height == second.height,
              appFrame.width > 0, appFrame.height > 0
        else { return nil }
        let scaleX = CGFloat(first.width) / appFrame.width
        let scaleY = CGFloat(first.height) / appFrame.height
        let crop = CGRect(
            x: (strip.minX - appFrame.minX) * scaleX, y: (strip.minY - appFrame.minY) * scaleY,
            width: strip.width * scaleX, height: strip.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: first.width, height: first.height))
        guard !crop.isEmpty, let one = Self.rgbaPixels(first, crop), let two = Self.rgbaPixels(second, crop) else {
            return nil
        }
        var changed = 0
        var offset = 0
        while offset < one.count {
            if abs(Int(one[offset]) - Int(two[offset])) > 12 || abs(Int(one[offset + 1]) - Int(two[offset + 1])) > 12
                || abs(Int(one[offset + 2]) - Int(two[offset + 2])) > 12 {
                changed += 1
            }
            offset += 4
        }
        return Double(changed) / Double(one.count / 4)
    }

    /// A screenshot once `strip` (in the app's points, read against `appFrame`) shows more than `colors` distinct
    /// colours, as text drawn there does, or the last one taken when `timeout` passes first.
    func screenshot(
        whenDrawnIn strip: CGRect, appFrame: CGRect, colors: Int = 10, timeout: TimeInterval
    ) -> XCUIScreenshot {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let shot = XCUIScreen.main.screenshot()
            if Date() >= deadline || (Self.distinctColors(shot, strip, appFrame) ?? 0) > colors { return shot }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
    }

    private static func distinctColors(_ shot: XCUIScreenshot, _ strip: CGRect, _ appFrame: CGRect) -> Int? {
        guard let image = shot.image.cgImage, appFrame.width > 0, appFrame.height > 0 else { return nil }
        let scaleX = CGFloat(image.width) / appFrame.width
        let scaleY = CGFloat(image.height) / appFrame.height
        let crop = CGRect(
            x: (strip.minX - appFrame.minX) * scaleX, y: (strip.minY - appFrame.minY) * scaleY,
            width: strip.width * scaleX, height: strip.height * scaleY
        ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !crop.isEmpty, let pixels = rgbaPixels(image, crop) else { return nil }
        var colors = Set<UInt32>()
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = UInt32(pixels[offset] / 4), green = UInt32(pixels[offset + 1] / 4)
            colors.insert(red << 16 | green << 8 | UInt32(pixels[offset + 2] / 4))
        }
        return colors.count
    }

    private static func rgbaPixels(_ image: CGImage, _ crop: CGRect) -> [UInt8]? {
        guard let cropped = image.cropping(to: crop) else { return nil }
        let width = cropped.width
        let height = cropped.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
