import UIKit
import XCTest
@testable import VoiceMux

final class GhosttyPhoneChromeContrastTests: XCTestCase {
    private typealias Palette = GhosttyPhoneChromePalette

    private struct Case {
        let name: String
        let color: UIColor
        let standard: CGFloat
        let high: CGFloat
    }

    private func traits(_ contrast: UIAccessibilityContrast, _ style: UIUserInterfaceStyle) -> UITraitCollection {
        UITraitCollection(traitsFrom: [
            UITraitCollection(accessibilityContrast: contrast),
            UITraitCollection(userInterfaceStyle: style)
        ])
    }

    private func alpha(
        _ color: UIColor,
        _ contrast: UIAccessibilityContrast,
        _ style: UIUserInterfaceStyle
    ) -> CGFloat {
        var alpha: CGFloat = 0
        color.resolvedColor(with: traits(contrast, style)).getRed(nil, green: nil, blue: nil, alpha: &alpha)
        return alpha
    }

    /// With Increase Contrast on, labels go to full strength and outlines to 45%, in dark and light alike.
    func testKeyBarLabelsAndOutlinesStrengthenWithIncreaseContrast() {
        let cases = [
            Case(name: "label", color: Palette.chromeForegroundUIColor, standard: 0.84, high: 1),
            Case(name: "secondary label", color: Palette.chromeSecondaryForegroundUIColor, standard: 0.78, high: 1),
            Case(name: "glass outline", color: Palette.toolbarGlassStrokeUIColor, standard: 0.16, high: 0.45),
            Case(name: "outline", color: Palette.toolbarStrokeUIColor, standard: 0.12, high: 0.45)
        ]
        for style in [UIUserInterfaceStyle.dark, .light] {
            for entry in cases {
                XCTAssertEqual(alpha(entry.color, .normal, style), entry.standard, accuracy: 0.001, entry.name)
                XCTAssertEqual(alpha(entry.color, .high, style), entry.high, accuracy: 0.001, entry.name)
            }
        }
    }

    /// The label keeps the system's own colour for the appearance; only its strength changes.
    func testIncreaseContrastKeepsTheLabelColour() {
        let high = traits(.high, .dark)
        let resolved = Palette.chromeForegroundUIColor.resolvedColor(with: high)
        XCTAssertEqual(resolved, UIColor.label.resolvedColor(with: high).withAlphaComponent(1))
    }
}
