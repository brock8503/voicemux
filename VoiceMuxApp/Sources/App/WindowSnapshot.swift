import UIKit

/// A window drawn as it is now, as a PNG: the report sheet's screenshot and the debug channel's.
enum WindowSnapshot {
    /// The window as a PNG; nil, with a `snapshot.failed` warning, when nothing could be drawn.
    @MainActor
    static func png(of window: UIWindow) -> Data? {
        let bounds = window.bounds
        var drew = false
        if !bounds.isEmpty {
            let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                drew = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
            }
            if drew, let png = image.pngData(), !png.isEmpty {
                return png
            }
        }
        VoiceMuxLog.warning(.app, "snapshot.failed", [
            "width": Int(bounds.width),
            "height": Int(bounds.height),
            "drew": drew,
        ])
        return nil
    }
}
