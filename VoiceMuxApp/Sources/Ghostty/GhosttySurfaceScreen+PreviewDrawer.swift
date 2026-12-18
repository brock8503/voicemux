import SwiftUI

extension GhosttySurfaceScreen {
    /// How far the preview drawer reaches up from this screen's bottom edge (`previewDrawerTop`), 0 with none up.
    /// The screen's bottom edge is the window's: the screen's frame runs to its bottom safe area.
    func previewDrawerOverlap(in screenProxy: GeometryProxy) -> CGFloat {
        GhosttyTerminalCoverModel.drawerOverlap(
            drawerTop: previewDrawerTop,
            screenBottom: screenProxy.frame(in: .global).maxY + screenProxy.safeAreaInsets.bottom
        )
    }
}
