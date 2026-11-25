import UIKit
import XCTest
@testable import Remux

/// The bundled monospaced face behind every Remux UI font.
final class RemuxFontTests: XCTestCase {
    func testAllFacesRegistered() {
        for name in RemuxFont.faceNames {
            XCTAssertNotNil(UIFont(name: name, size: 12), "\(name) is not registered")
        }
    }

    func testBodyUsesRegularFace() {
        XCTAssertEqual(RemuxFont.uiFont(.body).fontName, "JetBrainsMono-Regular")
    }

    func testBoldWeightResolvesToBoldFace() {
        XCTAssertEqual(RemuxFont.uiFont(.body, weight: .bold).fontName, "JetBrainsMono-Bold")
    }

    func testSemiboldWeightResolvesToSemiBoldFace() {
        XCTAssertEqual(RemuxFont.uiFont(.headline, weight: .semibold).fontName, "JetBrainsMono-SemiBold")
    }

    /// With no terminal size to follow (the host app may have set one), fonts scale with Dynamic Type.
    @MainActor
    func testUIFontScalesWithContentSize() {
        RemuxFontScale.shared.update(terminalFontSize: nil)
        let large = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        let regular = RemuxFont.uiFont(.body).pointSize
        let scaled = RemuxFont.uiFont(.body, compatibleWith: large).pointSize
        XCTAssertGreaterThan(scaled, regular)
    }

    @MainActor
    func testAppearanceSetsNavigationTitleFont() {
        RemuxFontAppearance.apply()
        let attrs = UINavigationBar.appearance().standardAppearance.titleTextAttributes
        XCTAssertEqual((attrs[.font] as? UIFont)?.familyName, "JetBrains Mono")
        let large = UINavigationBar.appearance().standardAppearance.largeTitleTextAttributes
        XCTAssertEqual((large[.font] as? UIFont)?.familyName, "JetBrains Mono")
    }

    @MainActor
    func testAppearanceSetsSemiBoldDoneButtonFont() {
        RemuxFontAppearance.apply()
        let done = UINavigationBar.appearance().scrollEdgeAppearance?.doneButtonAppearance.normal.titleTextAttributes
        XCTAssertEqual((done?[.font] as? UIFont)?.fontName, "JetBrainsMono-SemiBold")
    }
}
