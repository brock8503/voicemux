import SwiftUI

extension VoiceMuxAppPalette {
    /// The secondary ink (`sectionHeader`) when `isSecondary`, otherwise `other`: a row that dims when it's hidden
    /// or not chosen.
    static func secondary(
        when isSecondary: Bool, else other: some ShapeStyle = GhosttySheetPalette.primary
    ) -> AnyShapeStyle {
        isSecondary ? AnyShapeStyle(sectionHeader) : AnyShapeStyle(other)
    }
}
