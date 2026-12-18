import SwiftUI

/// The small gray ⓧ at the text's trailing edge that empties the composer, text and attachments, like a browser's
/// address bar. Centred on the text and over the send button below it.
struct GhosttyComposerClearButton: View {
    let identifier: String
    let action: () -> Void

    static let diameter: CGFloat = 20
    /// The text sits `editingContentInset` (8) in from the bar's edge and the send button's frame
    /// (`GhosttyComposeBar.controlSide`) flush with it, so the send button's centre is half that, less 8, in from
    /// the text's trailing edge.
    static let centreFromTextEdge: CGFloat = GhosttyComposeBar.controlSide / 2 - 8
    /// The text's trailing room: the button's width from its centre outwards, and a gap.
    static let textClearance: CGFloat = centreFromTextEdge + diameter / 2 + 6
    private static let tapSize: CGFloat = 44

    var body: some View {
        Button {
            Haptic.chromeControlPress()
            action()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(GhosttyPhoneChromePalette.toolbarButtonPressedFill, in: Circle())
                .frame(width: Self.tapSize, height: Self.tapSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(GhosttyComposerPressButtonStyle())
        // The 44 pt target's centre on the send button's.
        .offset(x: Self.tapSize / 2 - Self.centreFromTextEdge)
        .accessibilityLabel("Clear message")
        .accessibilityIdentifier(identifier)
    }
}
