import SwiftUI
import XCTest
@testable import VoiceMux

/// The navigation menu's glyphs, the +s and the header's back, settings and home, grow with the text size up to a cap
/// where they would outgrow their place.
@MainActor
final class TerminalNavigationGlyphFontTests: XCTestCase {
    func testAGlyphIsItsSizeAtTheDefaultTextSize() {
        XCTAssertEqual(width(scaled(.large)), width(fixed(17)), accuracy: 0.5)
    }

    func testAGlyphGrowsAtTheFirstAccessibilitySize() {
        let grown = width(scaled(.accessibility1))
        XCTAssertGreaterThan(grown, width(fixed(17)) + 2, "the + stays its default size")
        XCTAssertLessThan(grown, width(fixed(34)), "the + is already at its cap")
    }

    func testAGlyphStopsAtItsCapAtTheLargestTextSize() {
        XCTAssertEqual(width(scaled(.accessibility5)), width(fixed(34)), accuracy: 0.5)
    }

    private func scaled(_ size: DynamicTypeSize) -> some View {
        Image(systemName: "plus").terminalNavigationGlyphFont(17, maximum: 34).environment(\.dynamicTypeSize, size)
    }

    private func fixed(_ points: CGFloat) -> some View {
        Image(systemName: "plus").font(.system(size: points, weight: .semibold))
    }

    private func width(_ view: some View) -> CGFloat {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.uiImage?.size.width ?? 0
    }
}
