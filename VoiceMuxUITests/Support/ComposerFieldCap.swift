import CoreGraphics

extension ComposerLayoutChecker {
    /// In portrait the composer's stops let its text grow until the bar and the keyboard fill three quarters of the
    /// screen (`GhosttyComposerHeightStops`), so the bar starts no higher than a quarter down. In landscape the text
    /// stops at six lines (`maximumFieldHeight`).
    static func isPastFieldCap(_ field: CGRect, composer: CGRect, screen: CGRect) -> Bool {
        guard screen.height > screen.width else { return field.height > maximumFieldHeight }
        return composer.minY < screen.minY + (screen.height / 4) - tolerance
    }
}
