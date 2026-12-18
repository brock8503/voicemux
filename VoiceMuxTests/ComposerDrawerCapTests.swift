import UIKit
import XCTest
@testable import VoiceMux

/// The drawer's composer grows to six lines at the default text size; larger text scrolls inside sooner, never
/// under two lines, so the bar stays above the keyboard.
@MainActor
final class ComposerDrawerCapTests: XCTestCase {
    private let insets: CGFloat = 10

    private func font(_ size: CGFloat) -> UIFont {
        VoiceMuxFont.uiTerminalInput.withSize(size)
    }

    func testTheDefaultSizeKeepsSixLines() {
        let reference = font(VoiceMuxFontScale.referenceBodySize)
        XCTAssertEqual(
            GhosttyComposerHeightLimit.drawerCap(font: reference, verticalInsets: insets),
            GhosttyComposerHeightLimit.defaultCap(font: reference, verticalInsets: insets)
        )
    }

    func testSmallerTextKeepsSixOfItsLines() {
        let small = font(VoiceMuxFontScale.referenceBodySize * 0.8)
        XCTAssertEqual(
            GhosttyComposerHeightLimit.drawerCap(font: small, verticalInsets: insets),
            GhosttyComposerHeightLimit.defaultCap(font: small, verticalInsets: insets)
        )
    }

    func testLargeTextStopsAtTheDefaultSizesHeight() {
        let reference = GhosttyComposerHeightLimit.defaultCap(
            font: font(VoiceMuxFontScale.referenceBodySize), verticalInsets: insets
        )
        let large = font(VoiceMuxFontScale.referenceBodySize * 1.6)
        let cap = GhosttyComposerHeightLimit.drawerCap(font: large, verticalInsets: insets)
        XCTAssertEqual(cap, reference)
        XCTAssertLessThan(cap, GhosttyComposerHeightLimit.defaultCap(font: large, verticalInsets: insets))
    }

    func testTheLargestTextKeepsTwoLines() {
        let largest = font(VoiceMuxFontScale.referenceBodySize * 3.2)
        let cap = GhosttyComposerHeightLimit.drawerCap(font: largest, verticalInsets: insets)
        XCTAssertEqual(cap, ceil((largest.lineHeight * 2) + insets))
    }
}
