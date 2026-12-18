import SwiftUI

extension View {
    /// A scroll whose text runs on below its foot fades over that foot, so the cut reads as more to scroll; once
    /// scrolled to the end, or when all of it fits, nothing fades. `continues` keeps whether more is below.
    func fadesItsFootWhileMoreIsBelow(_ continues: Binding<Bool>) -> some View {
        onScrollGeometryChange(
            for: Bool.self,
            of: { $0.contentSize.height - $0.visibleRect.maxY > 1 },
            action: { _, more in continues.wrappedValue = more }
        )
        .mask { GhosttyRepairPanelScrollFade(fades: continues.wrappedValue) }
    }
}

/// The mask: whole, or fading out over its foot.
private struct GhosttyRepairPanelScrollFade: View {
    let fades: Bool

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .black.opacity(fades ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 32)
        }
    }
}
