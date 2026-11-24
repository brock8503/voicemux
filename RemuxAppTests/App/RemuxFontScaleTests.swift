import XCTest
import UIKit
@testable import Remux

@MainActor
final class RemuxFontScaleTests: XCTestCase {
    override func tearDown() {
        RemuxFontScale.shared.update(terminalFontSize: nil)
        super.tearDown()
    }

    func testNoTerminalSizeLeavesSystemSizes() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        XCTAssertNil(RemuxFontScale.shared.bodySize)
        XCTAssertEqual(
            RemuxFont.uiFont(.body, compatibleWith: large).pointSize,
            RemuxFontScale.referenceBodySize,
            accuracy: 0.01
        )
    }

    func testBodyMatchesTheTerminalGlyphSizeAtEveryContentSizeAndStylesKeepProportions() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let defaultRatio = RemuxFont.uiFont(.headline, compatibleWith: large).pointSize
            / RemuxFont.uiFont(.body, compatibleWith: large).pointSize

        RemuxFontScale.shared.update(terminalFontSize: 10)

        for category in [UIContentSizeCategory.large, .extraExtraExtraLarge] {
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let body = RemuxFont.uiFont(.body, compatibleWith: traits).pointSize
            let headline = RemuxFont.uiFont(.headline, compatibleWith: traits).pointSize
            XCTAssertEqual(body, 10 * 96 / 72, accuracy: 0.01, "\(category.rawValue)")
            XCTAssertEqual(headline / body, defaultRatio, accuracy: 0.01)
        }
    }
}
