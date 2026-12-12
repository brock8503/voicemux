import SwiftUI

/// A page's one commit action inside a Form (the controls audit's P3): the accent capsule, full width, on the page
/// rather than on a row's surface.
struct VoiceMuxPrimaryRowButton: View {
    let title: String
    let identifier: String
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                if isBusy { ProgressView() }
            }
            .frame(maxWidth: .infinity)
        }
        .fontWeight(.semibold)
        .controlSize(.large)
        .voicemuxPrimaryAction()
        .accessibilityIdentifier(identifier)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
    }
}
