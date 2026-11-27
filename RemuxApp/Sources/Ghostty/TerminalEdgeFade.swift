import SwiftUI

/// A soft blur and shadow where the terminal runs under the floating top bar and toolbar, in the manner of
/// iOS's scroll edge effect: text fades into the bars instead of being cut by them.
struct TerminalEdgeFade: View {
    enum Edge { case top, bottom }

    let edge: Edge
    let height: CGFloat
    /// The terminal's background, so the shadow darkens toward the edge without a grey cast.
    let tint: Color

    var body: some View {
        let toward: UnitPoint = edge == .top ? .top : .bottom
        let away: UnitPoint = edge == .top ? .bottom : .top
        Rectangle()
            .fill(.ultraThinMaterial)
            .opacity(0.35)
            .overlay(LinearGradient(colors: [tint.opacity(0.45), tint.opacity(0)], startPoint: toward, endPoint: away))
            .mask(LinearGradient(
                stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                        .init(color: .clear, location: 1)],
                startPoint: toward, endPoint: away
            ))
            .frame(height: max(0, height))
            .ignoresSafeArea(.container, edges: edge == .top ? .top : .bottom)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
