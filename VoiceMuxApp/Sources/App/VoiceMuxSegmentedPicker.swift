import SwiftUI

/// A pick of a few short options (the controls audit's P8): a segmented control where its segments fit, else the
/// app's menu picker, so a segment's label never clips at the large text sizes.
struct VoiceMuxSegmentedPicker<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    /// What the menu shows for `selection` when the segments don't fit.
    let valueTitle: String
    @ViewBuilder let options: () -> Options

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.segmented)
            VoiceMuxMenuPicker(title: title, selection: $selection, valueTitle: valueTitle, options: options)
                .tint(.secondary)
        }
    }
}
