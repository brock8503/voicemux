import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A copy of a Kitty inline image's pixels, taken when the image is tapped.
struct GhosttyTerminalImage: Identifiable, Equatable {
    let id: UUID
    let width: Int
    let height: Int
    let cgImage: CGImage

    /// `rgba` is Kitty's RGBA8 with straight alpha, `width * height * 4` bytes, rows top to bottom.
    init?(id: UUID = UUID(), width: Int, height: Int, rgba: Data) {
        guard width > 0, height > 0, rgba.count == width * height * 4,
              let provider = CGDataProvider(data: rgba as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                // Straight alpha, as Kitty sends it: premultiplying here would lose colour in faint pixels.
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              )
        else { return nil }
        self.id = id
        self.width = width
        self.height = height
        self.cgImage = cgImage
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    func pngData() -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
