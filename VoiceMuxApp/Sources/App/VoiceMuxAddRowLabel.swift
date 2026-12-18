import SwiftUI

/// The last row of a list the user adds to (the controls audit's D11): a plus and what it adds, in the accent. Every
/// list adds from inside itself with it, never from a toolbar plus: Toolbar & Composer, Shortcuts and a collection.
struct VoiceMuxAddRowLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // In the accent, title and plus, as every Settings row action is (P4): a List button's own tint is the
        // system blue.
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // A List's Label let a wrapped title run back under the plus at these sizes; here it wraps beside it.
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "plus")
                    Text(title)
                }
            } else {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: "plus")
                }
            }
        }
        .foregroundStyle(VoiceMuxAccent.fill)
    }
}
