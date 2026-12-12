import SwiftUI

extension Text {
    /// A switch's subtitle (the controls audit's P11): the second `Text` of a `Toggle`'s label, set in footnote in
    /// the secondary ink, so every switch's subtitle reads the same size whatever the system would pick:
    ///
    ///     Toggle(isOn: $isOn) {
    ///         Text("Bells and agents")
    ///         Text("Vibrate when a program rings the bell.").voicemuxToggleSubtitle()
    ///     }
    ///
    /// A `VStack` in the label would lose the system's title and subtitle layout and its VoiceOver reading.
    func voicemuxToggleSubtitle() -> Text {
        font(VoiceMuxFont.footnote).foregroundStyle(VoiceMuxAppPalette.sectionHeader)
    }
}
