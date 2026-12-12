import SwiftUI

/// Every reset's label (the controls audit's P6): the counter-clockwise arrow and the title, in the accent.
struct ResetToDefaultsLabel: View {
    var title = "Reset to Defaults"

    var body: some View {
        Label(title, systemImage: "arrow.counterclockwise")
            .font(VoiceMuxFont.body)
            .foregroundStyle(VoiceMuxAccent.fill)
    }
}
