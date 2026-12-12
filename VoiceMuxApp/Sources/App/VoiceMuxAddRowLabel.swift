import SwiftUI

/// The last row of a list the user adds to (the controls audit's D11): a plus in the accent and what it adds. Every
/// list adds from inside itself with it, never from a toolbar plus: Toolbar & Composer, Shortcuts and a collection.
struct VoiceMuxAddRowLabel: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: "plus")
                .foregroundStyle(VoiceMuxAccent.fill)
        }
    }
}
