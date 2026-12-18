import SwiftUI

/// A navigation menu glyph's font: `size` points at the default text size, growing with the text as the body does,
/// up to `maximum`, where it would outgrow its place.
private struct TerminalNavigationGlyphFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let maximum: CGFloat

    init(size: CGFloat, maximum: CGFloat) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.maximum = maximum
    }

    func body(content: Content) -> some View {
        content.font(.system(size: min(size, maximum), weight: .semibold))
    }
}

extension View {
    /// A semibold glyph of `size` points that grows with the text size up to `maximum`.
    func terminalNavigationGlyphFont(_ size: CGFloat, maximum: CGFloat) -> some View {
        modifier(TerminalNavigationGlyphFont(size: size, maximum: maximum))
    }
}
