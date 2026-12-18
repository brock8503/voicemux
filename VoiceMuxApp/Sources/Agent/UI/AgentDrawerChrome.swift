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

/// The drawer's heights, as last laid out, that say how much room its composer has: all of the drawer under the
/// top bar's margin but what else stands there (a status line, the unanswered row). At the largest text sizes the
/// set-up banner leaves the composer less than its text would take, and the bar ran under the keyboard.
struct AgentDrawerComposerRoom: Equatable {
    /// The space the drawer's stack is offered.
    var container: CGFloat = 0
    /// The stack's own height: more than `container` while its rows don't fit.
    var stack: CGFloat = 0
    var transcript: CGFloat = 0
    var composer: CGFloat = 0

    /// What the composer may take, padding included; nil until laid out.
    func composerRoom(topMargin: CGFloat) -> CGFloat? {
        guard container > 0, stack > 0, composer > 0 else { return nil }
        let others = stack - transcript - composer
        return container - others - topMargin
    }
}
