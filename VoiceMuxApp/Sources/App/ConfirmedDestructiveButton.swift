import SwiftUI

/// An action that removes something (the controls audit's P5): a destructive row whose title ends in "…", then a
/// confirmation that names what goes. A tap outside the dialog cancels; nothing runs until the red choice.
struct ConfirmedDestructiveButton: View {
    /// The row's title, without the "…".
    let title: String
    /// The dialog's question, as "Clear the logs?".
    let question: String
    /// The red choice in the dialog.
    let confirm: String
    let identifier: String
    let action: () -> Void

    @State private var isAsking = false

    var body: some View {
        Button("\(title)…", role: .destructive) { isAsking = true }
            .font(VoiceMuxFont.body)
            .accessibilityIdentifier(identifier)
            .confirmationDialog(question, isPresented: $isAsking, titleVisibility: .visible) {
                Button(confirm, role: .destructive, action: action)
                    .accessibilityIdentifier("\(identifier).confirm")
            }
    }
}
