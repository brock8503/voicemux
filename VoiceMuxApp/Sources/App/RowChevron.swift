import SwiftUI

/// The trailing chevron of a row that opens something but must stay a Button (a sheet, a cover, a tap that isn't
/// a push): the same glyph, size and ink as Home's rows, and hidden from VoiceOver, which reads the row instead.
struct RowChevron: View {
    static let systemName = "chevron.forward"
    static let font = Font.system(.body, weight: .semibold)
    static let scale = Image.Scale.small
    static let ink = VoiceMuxAppPalette.sectionHeader

    var body: some View {
        Image(systemName: Self.systemName)
            .font(Self.font)
            .imageScale(Self.scale)
            .foregroundStyle(Self.ink)
            .accessibilityHidden(true)
    }
}
