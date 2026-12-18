import SwiftUI
import XCTest
@testable import VoiceMux

final class GhosttyKeyboardChromeKeyLabelSizeTests: XCTestCase {
    func testTheDefaultAndSmallerSizesKeepTheDefaultLabel() {
        for size in [DynamicTypeSize.xSmall, .small, .medium, .large] {
            XCTAssertEqual(GhosttyKeyboardChromeSizing.keyLabelFontSize(for: size), 12, "\(size)")
            XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarKeyScale(for: size), 1, "\(size)")
        }
    }

    func testLargerSizesGrowTheLabelAndTheKeysInStep() {
        let sizes: [DynamicTypeSize] = [.large, .xLarge, .xxLarge, .xxxLarge, .accessibility1, .accessibility3]
        let labels = sizes.map(GhosttyKeyboardChromeSizing.keyLabelFontSize(for:))
        XCTAssertEqual(labels, labels.sorted(), "the label shrank as the text grew")
        XCTAssertGreaterThan(GhosttyKeyboardChromeSizing.keyLabelFontSize(for: .xxxLarge), 12)
        for size in sizes {
            XCTAssertEqual(
                GhosttyKeyboardChromeSizing.toolbarKeyScale(for: size),
                GhosttyKeyboardChromeSizing.keyLabelFontSize(for: size) / 12, accuracy: 0.001
            )
        }
    }

    func testTheLargestAccessibilitySizesStopAtTheCap() {
        for size in [DynamicTypeSize.accessibility3, .accessibility4, .accessibility5] {
            XCTAssertEqual(GhosttyKeyboardChromeSizing.keyLabelFontSize(for: size),
                           GhosttyKeyboardChromeSizing.largestKeyLabelFontSize, "\(size)")
        }
    }
}
