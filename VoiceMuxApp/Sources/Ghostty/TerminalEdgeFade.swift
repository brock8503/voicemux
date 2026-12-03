import SwiftUI

/// A soft blur and shadow where the terminal runs under the floating top bar and toolbar, in the manner of
/// iOS's scroll edge effect: text fades into the bars instead of being cut by them.
struct TerminalEdgeFade: View {
    enum Edge { case top, bottom }

    /// How strongly each edge blurs and darkens.
    struct Style {
        /// The blur's strength.
        let materialOpacity: Double
        /// The tint's opacity at the screen's edge, and partway in (at `location`), fading to none at the far end.
        let tintStops: [(opacity: Double, location: CGFloat)]
        /// How far from the edge the effect stays at full strength before it fades out.
        let solidFraction: CGFloat

        /// Under the status bar and top bar, which cover most of it.
        static let top = Style(materialOpacity: 0.35, tintStops: [(0.45, 0), (0, 1)], solidFraction: 0.45)
        /// Below the toolbar, where nothing else covers the rows: they blur and darken into the screen's edge.
        static let bottom = Style(materialOpacity: 0.85, tintStops: [(0.6, 0), (0.48, 0.4), (0, 1)], solidFraction: 0.4)
    }

    /// The bottom fade's height: the strip between the toolbar and the screen's edge, and on up behind the
    /// toolbar's glass, so the blur has begun before a row comes out below the toolbar.
    static func bottomHeight(safeAreaBottom: CGFloat, toolbarBottomPadding: CGFloat) -> CGFloat {
        safeAreaBottom + toolbarBottomPadding + 20
    }

    let edge: Edge
    let height: CGFloat
    /// The terminal's background, so the shadow darkens toward the edge without a grey cast.
    let tint: Color

    var body: some View {
        let toward: UnitPoint = edge == .top ? .top : .bottom
        let away: UnitPoint = edge == .top ? .bottom : .top
        let style = edge == .top ? Style.top : Style.bottom
        Rectangle()
            .fill(.ultraThinMaterial)
            .opacity(style.materialOpacity)
            .overlay(LinearGradient(
                stops: style.tintStops.map { .init(color: tint.opacity($0.opacity), location: $0.location) },
                startPoint: toward, endPoint: away
            ))
            .mask(LinearGradient(
                stops: [.init(color: .black, location: 0), .init(color: .black, location: style.solidFraction),
                        .init(color: .clear, location: 1)],
                startPoint: toward, endPoint: away
            ))
            .frame(height: max(0, height))
            .ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
