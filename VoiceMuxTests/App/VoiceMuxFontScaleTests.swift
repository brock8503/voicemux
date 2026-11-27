import XCTest
import UIKit
@testable import VoiceMux

@MainActor
final class VoiceMuxFontScaleTests: XCTestCase {
    override func tearDown() {
        VoiceMuxFontScale.shared.update(terminalFontSize: nil)
        super.tearDown()
    }

    func testNoTerminalSizeLeavesSystemSizes() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        XCTAssertNil(VoiceMuxFontScale.shared.bodySize)
        XCTAssertEqual(
            VoiceMuxFont.uiFont(.body, compatibleWith: large).pointSize,
            VoiceMuxFontScale.referenceBodySize,
            accuracy: 0.01
        )
    }

    func testBodyMatchesTheTerminalGlyphSizeAtEveryContentSizeAndStylesKeepProportions() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let defaultRatio = VoiceMuxFont.uiFont(.headline, compatibleWith: large).pointSize
            / VoiceMuxFont.uiFont(.body, compatibleWith: large).pointSize

        VoiceMuxFontScale.shared.update(terminalFontSize: 10)

        for category in [UIContentSizeCategory.large, .extraExtraExtraLarge] {
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let body = VoiceMuxFont.uiFont(.body, compatibleWith: traits).pointSize
            let headline = VoiceMuxFont.uiFont(.headline, compatibleWith: traits).pointSize
            XCTAssertEqual(body, 10 * 96 / 72, accuracy: 0.01, "\(category.rawValue)")
            XCTAssertEqual(headline / body, defaultRatio, accuracy: 0.01)
        }
    }
}
