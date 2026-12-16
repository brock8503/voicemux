import SwiftUI
import UIKit

/// The key bar's colours that follow Increase Contrast: with the setting on, its labels go to full strength and its
/// outlines to 45%, so the bar reads against any terminal theme.
extension GhosttyPhoneChromePalette {
    static let highContrastLabelOpacity: CGFloat = 1
    static let highContrastOutlineOpacity: CGFloat = 0.45

    static let chromeForegroundUIColor = contrastAware(.label, standard: 0.84, high: highContrastLabelOpacity)
    static let chromeSecondaryForegroundUIColor = contrastAware(
        .secondaryLabel,
        standard: 0.78,
        high: highContrastLabelOpacity
    )
    static let toolbarGlassStrokeUIColor = contrastAware(.label, standard: 0.16, high: highContrastOutlineOpacity)
    static let toolbarStrokeUIColor = contrastAware(.label, standard: 0.12, high: highContrastOutlineOpacity)

    /// `color` at `standard` opacity, or at `high` when Increase Contrast is on.
    static func contrastAware(_ color: UIColor, standard: CGFloat, high: CGFloat) -> UIColor {
        UIColor { traits in
            let alpha = traits.accessibilityContrast == .high ? high : standard
            return color.resolvedColor(with: traits).withAlphaComponent(alpha)
        }
    }
}
