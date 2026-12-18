import SwiftUI

/// The agent drawer's top bar, floating over what is under it: the transcript starts below the bar at rest and
/// scrolls up under it, to `textTopGap` from the sheet's top, the foot of the grabber's drag area. Nothing is behind
/// the bar, so the text shows beside the orb; the transcript fades itself out by that edge (`agentDrawerTopFade`),
/// under a short band of the sheet's material, `topFadeHeight` deep. (iOS 26's soft scroll edge draws nothing here:
/// the bar isn't a safe area bar.) Lines in the bar that aren't controls carry their own surface
/// (`agentDrawerLineSurface`).
///
/// `content` gets the top margin its scroll view takes, the bar's height less the gap and no less than the fade's
/// foot, so the bar can grow (a banner under the orb, another button in its row) and the text still starts below it.
struct AgentDrawerFloatingTopBar<Bar: View, Content: View>: View {
    @ViewBuilder let bar: () -> Bar
    @ViewBuilder let content: (_ topMargin: CGFloat) -> Content

    /// How close to the sheet's top the text scrolls: no closer than the grabber's drag area reaches.
    static var textTopGap: CGFloat { AgentDrawerChrome.dragAreaDepth }
    /// How deep the fade at the sheet's top runs, from the sheet's top edge to clear.
    static var topFadeHeight: CGFloat { 30 }

    /// The transcript's top margin: below the bar, and at least past the fade under the orb's row
    /// (`AgentDrawerChrome.fadeClearDepth`), so the first row starts fully drawn at rest.
    static func contentTopMargin(barHeight: CGFloat) -> CGFloat {
        max(barHeight - textTopGap, AgentDrawerChrome.fadeClearDepth + (AgentDrawerChrome.topFade?.height ?? 0))
    }

    /// The bar's height as last laid out; until then, the orb row's alone.
    @State private var barHeight = AgentDrawerView.orbRowTopPadding + AgentOrbButtonMetrics.target.height

    var body: some View {
        content(Self.contentTopMargin(barHeight: barHeight))
            .padding(.top, Self.textTopGap)
            .overlay(alignment: .top) { topFade }
            .overlay(alignment: .top) {
                bar()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { barHeight = $0 })
                    // Read first, as it is drawn on top. A container of its own: given the priority alone, the
                    // bar's one control (the orb, with no banner up) took the whole bar's frame.
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
            }
    }

    /// Solid behind the grabber, clear `topFadeHeight` down.
    private var topFade: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.3),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(height: Self.topFadeHeight)
            // Out to the sheet's sides: in landscape the content stays inside the safe area, and a band its width
            // left the text unfaded by the sheet's leading edge.
            .ignoresSafeArea(.container, edges: .horizontal)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
