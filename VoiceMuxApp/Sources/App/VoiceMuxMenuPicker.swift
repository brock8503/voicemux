import SwiftUI

/// A menu-style picker drawn in the app font. `Picker` with `.pickerStyle(.menu)` draws its value in UIKit's
/// menu button, which `.font` doesn't reach, so the value stayed in the system font beside text in JetBrains Mono.
/// The options are a `Picker`'s content, shown inline in the menu with a check on the selected one.
struct VoiceMuxMenuPicker<Selection: Hashable, Options: View>: View {
    let title: String
    @Binding var selection: Selection
    /// What the menu shows for `selection`.
    let valueTitle: String
    /// Whether `title` leads the row; without it the picker is only its value, for a row that names it already.
    var showsTitle = true
    @ViewBuilder let options: () -> Options

    var body: some View {
        if showsTitle {
            LabeledContent {
                menu
            } label: {
                Text(title)
            }
        } else {
            menu
        }
    }

    private var menu: some View {
        Menu {
            Picker(title, selection: $selection, content: options)
                .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(valueTitle)
                    // When a long value ("JetBrains Mono (default)") wraps at accessibility sizes, its lines
                    // line up on the left like every other row's, not centered under each other.
                    .multilineTextAlignment(.leading)
                    .accessibilityHidden(true)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .font(VoiceMuxFont.body)
            // A full row's height to tap, not the text's.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        // As a menu-style Picker reads: its title, then its value. The label's text and chevron are hidden, so
        // they aren't read again.
        .accessibilityLabel("\(title), \(valueTitle)")
    }
}
