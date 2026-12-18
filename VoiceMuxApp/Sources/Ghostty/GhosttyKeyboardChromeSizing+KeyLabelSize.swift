import SwiftUI
import UIKit

extension GhosttyKeyboardChromeSizing {
    /// The largest a toolbar key's label grows to with Dynamic Type: at this size "shift" still fits a key
    /// widened as much (`toolbarKeyScale`), and the label stays inside the dock buttons' height.
    static let largestKeyLabelFontSize: CGFloat = 16

    /// The toolbar keys' label size for the user's text size: the default at the default size and below, growing
    /// as the caption style does above it, up to `largestKeyLabelFontSize`.
    static func keyLabelFontSize(for size: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let scaled = UIFontMetrics(forTextStyle: .caption1).scaledValue(for: keyLabelFontSize, compatibleWith: traits)
        return min(max(keyLabelFontSize, scaled.rounded()), largestKeyLabelFontSize)
    }

    /// How much wider the toolbar's keys are than at the default size, so their labels fit as they do there.
    static func toolbarKeyScale(for size: DynamicTypeSize) -> CGFloat {
        keyLabelFontSize(for: size) / keyLabelFontSize
    }
}

extension GhosttyKeyboardChrome {
    /// The toolbar keys' label size at the user's text size.
    var keyLabelFontSize: CGFloat {
        GhosttyKeyboardChromeSizing.keyLabelFontSize(for: dynamicTypeSize)
    }

    /// A toolbar key's width: the compact or regular one, widened with its label at larger text sizes.
    var toolbarKeyWidth: CGFloat {
        (isCompact ? GhosttyKeyboardChromeSizing.compactToolbarKeyWidth : GhosttyKeyboardChromeSizing.toolbarKeyWidth)
            * GhosttyKeyboardChromeSizing.toolbarKeyScale(for: dynamicTypeSize)
    }
}
