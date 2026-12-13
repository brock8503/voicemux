import SwiftUI

/// The last row of a list the user adds to (the controls audit's D11): a plus and what it adds, in the accent. Every
/// list adds from inside itself with it, never from a toolbar plus: Toolbar & Composer, Shortcuts and a collection.
struct VoiceMuxAddRowLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        // In the accent, title and plus, as every Settings row action is (P4): a List button's own tint is the
        // system blue.
        Label {
            Text(title)
        } icon: {
            Image(systemName: "plus")
        }
        .foregroundStyle(VoiceMuxAccent.fill)
    }
}
