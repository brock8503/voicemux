import SwiftUI

/// A pick of a few short options (the controls audit's P8): a segmented control where its segments fit, else the
/// app's menu picker, so a segment's label never clips at the large text sizes. At the accessibility sizes it is
/// always the menu: on its side the row is wide enough for the segments' ideal width, but UIKit then shrinks their
/// labels far below the text size to fit.
struct VoiceMuxSegmentedPicker<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    /// What the menu shows for `selection` when the segments don't fit.
    let valueTitle: String
    @ViewBuilder let options: () -> Options

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            menu
        } else {
            ViewThatFits(in: .horizontal) {
                Picker(title, selection: $selection, content: options)
                    .pickerStyle(.segmented)
                menu
            }
        }
    }

    private var menu: some View {
        VoiceMuxMenuPicker(title: title, selection: $selection, valueTitle: valueTitle, options: options)
            .tint(.secondary)
    }
}
