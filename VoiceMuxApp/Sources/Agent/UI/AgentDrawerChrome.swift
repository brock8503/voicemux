import SwiftUI

/// The drawer's chrome (user pick B, 2026-12-17): the transcript shows clear under the X and the orb, each control
/// lifts off it with a small shadow, and the sheet wears the composer's glass, so the two read as one surface.
enum AgentDrawerChrome {
    struct ControlShadow: Equatable {
        let radius: CGFloat
        let yOffset: CGFloat
        let opacity: Double
    }

    enum SheetBackground: Equatable {
        /// The composer's tinted glass, hairline and shadow.
        case composerGlass
    }

    /// The transcript fading toward its top edge, so a row scrolling under the controls softens before it goes.
    struct TopFade: Equatable {
        let height: CGFloat
        let edgeOpacity: Double

        var stops: [(opacity: Double, location: Double)] { [(edgeOpacity, 0), (1, 1)] }
    }

    static let controlShadow = ControlShadow(radius: 3, yOffset: 1, opacity: 0.35)
    static let sheetBackground = SheetBackground.composerGlass
    /// B1, the user's pick from the fade mocks (2026-12-17), clear at its edge: the user wants the text and icons
    /// gone before the grabber's drag area, then a gradual fade, 20 pt, to full.
    static let topFade: TopFade? = TopFade(height: 20, edgeOpacity: 0)
    /// How far below the sheet's top the grabber's drag area runs: its hit area ends 19.2 pt down on iOS 26.4. The
    /// transcript starts here, so no row draws in, beside or above it.
    static let dragAreaDepth: CGFloat = 20
    /// The sheet's own corner on iOS 26, so the glass meets its edge.
    static let sheetCornerRadius: CGFloat = 38
}

extension View {
    /// A small shadow under the drawer's X or orb, now that no material sits behind them.
    func agentDrawerControlShadow() -> some View {
        let shadow = AgentDrawerChrome.controlShadow
        return self.shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.yOffset)
    }

    /// The transcript's top-edge fade, when one is picked.
    @ViewBuilder
    func agentDrawerTopFade(_ fade: AgentDrawerChrome.TopFade? = AgentDrawerChrome.topFade) -> some View {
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

    /// The drawer sheet in the composer's glass.
    func agentDrawerSheetBackground() -> some View {
        presentationBackground {
            Color.clear
                .ghosttyChromeGlass(
                    in: RoundedRectangle(cornerRadius: AgentDrawerChrome.sheetCornerRadius, style: .continuous),
                    isInteractive: false
                )
                .ignoresSafeArea()
        }
    }
}
