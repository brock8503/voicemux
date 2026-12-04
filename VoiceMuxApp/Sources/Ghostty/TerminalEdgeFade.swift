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

    /// How far above the surface at the bottom the bottom fade ends, as the top fade ends below the top bar,
    /// and how far below that surface's top edge it reaches full strength.
    static let bottomMargin: CGFloat = 20

    /// How far above and below the drawer's top edge its fade reaches.
    static let drawerFadeAbove: CGFloat = 32
    static let drawerFadeBelow: CGFloat = 12

    /// Where the bottom fade sits, measured up from the screen's bottom edge.
    struct BottomFrame: Equatable {
        /// From the fade's bottom to its top.
        var height: CGFloat
        /// From the screen's bottom edge to the fade's bottom.
        var bottom: CGFloat
        /// The part, at its top, over which it fades out.
        var fadeLength: CGFloat
    }

    /// The bottom fade for the surface at the bottom, whose top edge it straddles: rows fade out as they reach
    /// it instead of running hard against it. Over the bar, the toolbar and the compose bar it carries on to the
    /// screen's edge, as they don't cover the strip below them. Over the agent's drawer it is only the band at
    /// the drawer's top edge, so the sheet's glass shows the terminal as it is. In one coordinate space:
    /// `chromeTop` is the top of the bar, toolbar and compose bar, and `drawerTop` the drawer's top while it is
    /// up.
    static func bottomFrame(screenBottom: CGFloat, chromeTop: CGFloat, drawerTop: CGFloat?) -> BottomFrame {
        if let drawerTop, drawerTop < chromeTop {
            // Over the bars the fade has their transparent stretches to show in as well; above the drawer's
            // solid edge it has only what is above, so it reaches a little higher there to read as a fade. Full
            // strength just under the edge, where the sheet's glass takes over.
            return BottomFrame(
                height: drawerFadeAbove + drawerFadeBelow, bottom: max(0, screenBottom - drawerTop - drawerFadeBelow),
                fadeLength: drawerFadeAbove
            )
        }
        // The bars are glass the rows show through, so the fade carries on fading a little way under them.
        return BottomFrame(
            height: max(0, screenBottom - chromeTop + bottomMargin), bottom: 0, fadeLength: 2 * bottomMargin
        )
    }

    let edge: Edge
    let height: CGFloat
    /// The part, at the far end from the edge, over which it fades out; nil for the style's own proportion.
    var fadeLength: CGFloat?
    /// The terminal's background, so the shadow darkens toward the edge without a grey cast.
    let tint: Color

    var body: some View {
        let toward: UnitPoint = edge == .top ? .top : .bottom
        let away: UnitPoint = edge == .top ? .bottom : .top
        let style = edge == .top ? Style.top : Style.bottom
        let solidFraction = fadeLength.map { height > 0 ? max(0, 1 - $0 / height) : 0 } ?? style.solidFraction
        Rectangle()
            .fill(.ultraThinMaterial)
            .opacity(style.materialOpacity)
            .overlay(LinearGradient(
                stops: style.tintStops.map { .init(color: tint.opacity($0.opacity), location: $0.location) },
                startPoint: toward, endPoint: away
            ))
            .mask(LinearGradient(
                stops: [.init(color: .black, location: 0), .init(color: .black, location: solidFraction),
                        .init(color: .clear, location: 1)],
                startPoint: toward, endPoint: away
            ))
            .frame(height: max(0, height))
            .ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
