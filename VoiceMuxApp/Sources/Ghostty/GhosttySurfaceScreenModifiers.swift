import SwiftUI
import UIKit

/// Lets the composer's keyboard go when a shake is about to open the report, and tracks the report being up.
struct ReleasesKeyboardForFeedbackReport: ViewModifier {
    @Binding var isPresented: Bool
    let release: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .feedbackReportWillPresent)) { _ in
                isPresented = true
                release()
            }
            .onReceive(NotificationCenter.default.publisher(for: .feedbackReportDidDismiss)) { _ in
                isPresented = false
            }
    }
}

/// The close confirmation a tmux key binding asks for (`confirm-before kill-pane`), as the menu words it.
struct GhosttyBindingCloseDialog: ViewModifier {
    @Binding var request: GhosttyBindingCloseRequest?
    let perform: (GhosttyBindingCloseRequest) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            request?.confirmation.title ?? "",
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            titleVisibility: .visible,
            presenting: request
        ) { request in
            Button(request.confirmation.action, role: .destructive) { perform(request) }
                .accessibilityIdentifier("tmuxBinding.close.confirm")
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.confirmation.message)
        }
    }
}
