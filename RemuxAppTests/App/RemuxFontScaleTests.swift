import XCTest
import UIKit
@testable import Remux

@MainActor
final class RemuxFontScaleTests: XCTestCase {
    override func tearDown() {
        RemuxFontScale.shared.update(fontSize: nil)
        super.tearDown()
    }

    func testDefaultSettingLeavesSystemSizes() {
        XCTAssertEqual(RemuxFontScale.factor(forFontSize: nil), 1)
    }

    func testBodyMatchesTheSettingsFontSizeAndOtherStylesKeepProportions() {
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let defaultHeadline = RemuxFont.uiFont(.headline, compatibleWith: large).pointSize
        let defaultBody = RemuxFont.uiFont(.body, compatibleWith: large).pointSize

        RemuxFontScale.shared.update(fontSize: 12)

        let body = RemuxFont.uiFont(.body, compatibleWith: large).pointSize
        let headline = RemuxFont.uiFont(.headline, compatibleWith: large).pointSize
        XCTAssertEqual(body, 12, accuracy: 0.01)
        XCTAssertEqual(headline / body, defaultHeadline / defaultBody, accuracy: 0.01)
    }
}
