import SwiftUI

/// A shadow under glass chrome, black.
struct ChromeShadow: Equatable {
    let radius: CGFloat
    let yOffset: CGFloat
    let opacity: Double

    /// The light shadow the user picked for the drawer's controls and the composer (B, 2026-12-17).
    static let light = ChromeShadow(radius: 3, yOffset: 1, opacity: 0.35)
}

/// Content fading toward its top edge: `edgeOpacity` at the edge, full `height` below it.
struct TopEdgeFade: Equatable {
    let height: CGFloat
    let edgeOpacity: Double

    var stops: [(opacity: Double, location: Double)] { [(edgeOpacity, 0), (1, 1)] }

    /// B1 (2026-12-17): 20 pt, from 45% at the edge.
    static let light = TopEdgeFade(height: 20, edgeOpacity: 0.45)
}

extension View {
    func chromeShadow(_ shadow: ChromeShadow) -> some View {
        self.shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.yOffset)
    }

    /// The chrome glass's shadow: `shadow`, or the toolbar's own when nil.
    @ViewBuilder
    func chromeGlassShadow(_ shadow: ChromeShadow?) -> some View {
        if let shadow {
            chromeShadow(shadow)
        } else {
            self.shadow(color: GhosttyPhoneChromePalette.toolbarGlassShadow, radius: 13, y: 7)
        }
    }

    /// Fades this view toward its top edge, when there is a fade.
    @ViewBuilder
    func topEdgeFade(_ fade: TopEdgeFade?) -> some View {
        if let fade {
            mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: fade.stops.map { .init(color: .black.opacity($0.opacity), location: $0.location) },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: fade.height)
                    Color.black
                }
            }
        } else {
            self
        }
    }

    /// A band of `background` over what lies just above this view, `fade.height` deep, so what shows there fades to
    /// `fade.edgeOpacity` where it meets this view's top edge.
    func topEdgeBand(_ fade: TopEdgeFade, background: Color) -> some View {
        overlay(alignment: .top) {
            LinearGradient(
                colors: [background.opacity(0), background.opacity(1 - fade.edgeOpacity)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: fade.height)
            .offset(y: -fade.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
