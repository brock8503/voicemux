import SwiftUI

/// A soft blur and shadow at the screen's top and bottom edges, where the terminal runs under the floating top
/// bar and toolbar, in the manner of iOS's scroll edge effect. The two edges mirror each other.
struct TerminalEdgeFade: View {
    enum Edge { case top, bottom }

    /// How strongly the fade blurs and darkens.
    struct Style: Equatable {
        /// The blur's strength.
        let materialOpacity: Double
        /// The tint's opacity at the screen's edge, and partway in (at `location`), fading to none at the far end.
        let tintStops: [TintStop]
        /// How far from the edge the effect stays at full strength before it fades out.
        let solidFraction: CGFloat

        struct TintStop: Equatable {
            let opacity: Double
            let location: CGFloat
        }

        /// Under the status bar and top bar, which cover most of it; the bottom edge mirrors it.
        static let top = Style(
            materialOpacity: 0.35,
            tintStops: [TintStop(opacity: 0.45, location: 0), TintStop(opacity: 0, location: 1)],
            solidFraction: 0.45
        )
    }

    /// How tall the fade is at `edge`: half of the top bar's reach, the safe area and 20 points, at the top, and
    /// the same at the bottom, measured up from the screen's bottom edge, whatever surface is there.
    static func height(of edge: Edge, safeAreaTop: CGFloat) -> CGFloat {
        (safeAreaTop + 20) / 2
    }

    /// How the fade at `edge` blurs and darkens: the bottom mirrors the top.
    static func style(of edge: Edge) -> Style {
        .top
    }

    let edge: Edge
    let height: CGFloat
    /// The terminal's background, so the shadow darkens toward the edge without a grey cast.
    let tint: Color

    var body: some View {
        let toward: UnitPoint = edge == .top ? .top : .bottom
        let away: UnitPoint = edge == .top ? .bottom : .top
        let style = Self.style(of: edge)
        let solidFraction = style.solidFraction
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
            // Nothing for VoiceOver: the material's view stayed in reach with only `accessibilityHidden`.
            .accessibilityRepresentation { EmptyView() }
    }
}
