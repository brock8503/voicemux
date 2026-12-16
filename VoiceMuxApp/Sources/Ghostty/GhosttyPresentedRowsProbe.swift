#if DEBUG
import UIKit

/// The rows probe (`VOICEMUX_UI_TEST_ROW_ORACLE=1`, with the scroll probe on): every frame the scroll probe reads, it
/// also reads the pixels on screen down the pane's left edge, where a test program's rows carry their marks
/// (`GhosttyRowMarks`), and gives them to a `GhosttyRowMarkOracle`. It reads the frame the window shows, as the user
/// sees it, held pictures and all, not the terminal's rows, which run ahead of it. It starts at the first scroll.
@MainActor
final class GhosttyPresentedRowsProbe {
    static let isEnabled = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_ROW_ORACLE"] == "1"
    static let shared = GhosttyPresentedRowsProbe()

    /// How wide a strip it reads from the pane's left edge, in points: the padding and a mark's cells, at any font.
    static let stripWidth: CGFloat = 64
    /// Points it leaves out at the pane's top and bottom, where a row may be cut by the pane's edge.
    static let edge: CGFloat = 24

    private var oracle = GhosttyRowMarkOracle()
    /// Whether the user has scrolled yet: frames before, the pane fading in as it opens, aren't checked.
    private var hasMoved = false

    var report: String { oracle.report }

    /// Reads the frame on screen in `pane` at `time`, the user scrolling it (`moving`) or not. It draws the pane and
    /// what it holds (a held picture included), not the window: the toolbars, the keyboard and their fades over the
    /// pane are the app's chrome, not its rows.
    func read(_ pane: UIView, time: Double, moving: Bool) {
        guard Self.isEnabled, pane.window != nil else { return }
        hasMoved = hasMoved || moving
        guard hasMoved else { return }
        let strip = CGRect(
            x: 0, y: Self.edge, width: Self.stripWidth, height: (pane.bounds.height - 2 * Self.edge).rounded(.down)
        )
        guard strip.height >= 20, let pixels = Self.pixels(of: pane, in: strip) else { return }
        let width = Int(strip.width)
        let readings = (0..<Int(strip.height)).map { row in
            GhosttyRowMarkOracle.reading(of: (0..<width).map { column in
                let index = (row * width + column) * 4
                return GhosttyRowMarks.Pixel(pixels[index], pixels[index + 1], pixels[index + 2])
            })
        }
        oracle.observe(readings, time: time, moving: moving)
    }

    /// `view`'s pixels in `strip`, one a point, as red, green, blue, alpha, the top row first: what the screen shows
    /// now, the renderer's layer included (`afterScreenUpdates: false` takes the frame on screen, not a new one).
    private static func pixels(of view: UIView, in strip: CGRect) -> [UInt8]? {
        let width = Int(strip.width)
        let height = Int(strip.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // UIKit's way up, then the strip's corner at the origin.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -strip.minX, y: -strip.minY)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            return view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        return drew ? pixels : nil
    }
}
#endif
