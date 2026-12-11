import SwiftUI
import UIKit

/// What one pass of `GhosttySurfaceScreen.body` works out from the screen's geometry and state, read once and handed
/// to each part of the body that draws from it.
struct GhosttySurfaceScreenLayout {
    /// The screen's own geometry.
    let screenProxy: GeometryProxy
    let renderedKeyboardMode: GhosttyKeyboardChromeMode
    let chrome: GhosttyPhoneChromeLayout
    let bottomChromeHeight: CGFloat
    let dockReservation: CGFloat
    let dockPlaceHeight: CGFloat
    /// With the keyboard up only: a row the keyboard took down may not have said it's gone yet.
    let spellingRowShortfall: CGFloat
    let terminalCover: GhosttyTerminalCoverModel
    /// What covers this screen's terminal, for its panes' slide: only while it is in front.
    let paneCover: CGFloat
    /// And for a full-screen program's rows, which may reach into the agent's bar's clear margin.
    let programCover: CGFloat
    let screenProjection: GhosttyTerminalScreenPresentationProjection
    let terminalResponderFocusPolicy: GhosttyTerminalResponderFocusPolicy

    /// From the terminal's bottom edge to the screen's: the agent's bar's place, the toolbar row and the home
    /// indicator's inset, which no keyboard changes.
    var terminalBottomInset: CGFloat { terminalCover.terminalBottomInset }
    var readiness: TerminalReadinessSnapshot { screenProjection.readiness }
    var interactionProjection: GhosttyTerminalInteractionProjection { screenProjection.interaction }
}
