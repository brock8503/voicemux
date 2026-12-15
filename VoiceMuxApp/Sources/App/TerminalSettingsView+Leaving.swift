import SwiftUI

extension View {
    /// Settings' way out, Done as a sheet and Back when pushed, asking first while `settings` holds a change it
    /// can't save, as a form's X does: Keep Editing stays, Discard leaves without it.
    func askingBeforeLeaving(_ settings: TerminalSettingsView) -> some View {
        modifier(SettingsLeaving(settings: settings))
    }
}

private struct SettingsLeaving: ViewModifier {
    let settings: TerminalSettingsView

    private var asks: Bool { settings.unsavedProblem != nil }

    func body(content: Content) -> some View {
        content
            // Pushed: the system's Back can't ask, so while there is something to ask about, Settings' own does.
            .navigationBarBackButtonHidden(settings.onDone == nil && asks)
            .toolbar {
                if let onDone = settings.onDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { leave(onDone) }
                            .accessibilityIdentifier("terminal.settings.done")
                    }
                } else if asks {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { settings.isAskingToLeave = true } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .accessibilityLabel("Back")
                        .accessibilityIdentifier("settings.back")
                    }
                }
            }
            .interactiveDismissDisabled(asks)
            .onSheetDismissAttempt {
                if asks { settings.isAskingToLeave = true }
            }
            .environment(settings.pageLeaving)
            .onAppear { settings.pageLeaving.closeSettings = settings.onDone }
            .alert(
                "Discard Changes?",
                isPresented: settings.$isAskingToLeave,
                presenting: settings.unsavedProblem
            ) { _ in
                Button("Discard", role: .destructive) {
                    if let onDone = settings.onDone { onDone() } else { settings.dismissSettings() }
                }
                .accessibilityIdentifier("settings.discard")
                Button("Keep Editing", role: .cancel) {}
                    .accessibilityIdentifier("settings.keep-editing")
            } message: { problem in
                Text(problem)
            }
    }

    private func leave(_ onDone: () -> Void) {
        if asks {
            settings.isAskingToLeave = true
        } else {
            onDone()
        }
    }
}
