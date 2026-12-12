import SwiftUI

/// The agent drawer's top bar, floating over what is under it: the transcript starts below the bar at rest and
/// scrolls up under it, to `textTopGap` from the sheet's top. A strip of the sheet's material behind the bar fades
/// the text out as it passes under, so the bar's controls stay readable and usable over it. (iOS 26's soft scroll
/// edge draws nothing here: the bar isn't a safe area bar.)
///
/// `content` gets the top margin its scroll view takes, the bar's height less the gap, so the bar can grow (a
/// banner under the orb, another button in its row) and the text still starts below it.
struct AgentDrawerFloatingTopBar<Bar: View, Content: View>: View {
    @ViewBuilder let bar: () -> Bar
    @ViewBuilder let content: (_ topMargin: CGFloat) -> Content

    /// How close to the sheet's top the text scrolls.
    static var textTopGap: CGFloat { 8 }
    /// How far below the bar the fade runs on, to clear.
    static var fadeTail: CGFloat { 14 }

    /// The bar's height as last laid out; until then, the orb row's alone.
    @State private var barHeight = AgentDrawerView.orbRowTopPadding + AgentOrbButtonMetrics.target.height

    var body: some View {
        content(max(barHeight - Self.textTopGap, 0))
            .padding(.top, Self.textTopGap)
            .overlay(alignment: .top) {
                bar()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { barHeight = $0 })
                    .padding(.bottom, Self.fadeTail)
                    .background { fade }
                    // Read first, as it is drawn on top. A container of its own: given the priority alone, the
                    // bar's one control (the orb, with no banner up) took the whole bar's frame.
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
            }
    }

    /// Solid at the sheet's top, clear at the fade's foot.
    private var fade: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.55),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            // Out to the sheet's sides: in landscape the bar stays inside the safe area, and a strip its width
            // left the text unfaded by the sheet's leading edge.
            .ignoresSafeArea(.container, edges: .horizontal)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
