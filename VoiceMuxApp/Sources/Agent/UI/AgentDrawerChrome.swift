import SwiftUI

/// The drawer's chrome (user pick B, 2026-12-17): the transcript shows clear under the X and the orb, each control
/// lifts off it with a small shadow, and the sheet wears the composer's glass, so the two read as one surface.
enum AgentDrawerChrome {
    enum SheetBackground: Equatable {
        /// The composer's tinted glass, hairline and shadow.
        case composerGlass
    }

    static let controlShadow = ChromeShadow.light
    static let sheetBackground = SheetBackground.composerGlass
    /// B1, the user's pick from the fade mocks (2026-12-17), clear at its edge: the user wants the text and icons
    /// gone before the grabber's drag area, then a gradual fade, 20 pt, to full.
    static let topFade: TopEdgeFade? = TopEdgeFade(height: 20, edgeOpacity: 0)
    /// How far below the sheet's top the grabber's drag area runs: its hit area ends 19.2 pt down on iOS 26.4. The
    /// transcript starts here, so no row draws in, beside or above it.
    static let dragAreaDepth: CGFloat = 20
    /// Option a (user, 2026-12-18): how far down the transcript stays clear before `topFade` starts, from its top,
    /// `dragAreaDepth` below the sheet's, to the foot of the orb's row, so no text shows by the Stop X or the orb.
    static var fadeClearDepth: CGFloat {
        AgentDrawerView.orbRowTopPadding + AgentOrbButtonMetrics.target.height - dragAreaDepth
    }
    /// The sheet's own corner on iOS 26, so the glass meets its edge.
    static let sheetCornerRadius: CGFloat = 38
}

extension View {
    /// A small shadow under the drawer's X or orb, now that no material sits behind them.
    func agentDrawerControlShadow() -> some View {
        chromeShadow(AgentDrawerChrome.controlShadow)
    }

    /// The transcript's top-edge fade: clear down past the orb's row, then `AgentDrawerChrome.topFade`.
    func agentDrawerTopFade() -> some View {
        topEdgeFade(AgentDrawerChrome.topFade.map {
            TopEdgeFade(height: $0.height, edgeOpacity: $0.edgeOpacity, clearDepth: AgentDrawerChrome.fadeClearDepth)
        })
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
