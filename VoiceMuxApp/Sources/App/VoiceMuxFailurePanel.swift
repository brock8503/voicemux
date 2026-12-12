import SwiftUI
import UIKit

/// The app's own failure, when VoiceMux can't go on (its library or settings couldn't be read): what happened in
/// words, the technical details only behind Copy Details, and the way back to Home where there is one.
struct VoiceMuxFailurePanel: View {
    static let title = "Something went wrong"
    static let copyDetails = "Copy Details"
    static let backToHome = "Back to Home"

    let message: String
    /// The error as the code describes it, for a report; never on screen.
    let details: String
    /// Nil when there is no Home to go back to, as when the app couldn't start.
    let onBackToHome: (() -> Void)?

    @State private var copied = false

    init(
        message: String = "VoiceMux couldn’t read what it needs. Try again, or copy the details for a report.",
        details: String,
        onBackToHome: (() -> Void)?
    ) {
        self.message = message
        self.details = details
        self.onBackToHome = onBackToHome
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: ErrorSeverity.error.systemImage)
                .font(.system(size: 36))
                .foregroundStyle(ErrorSeverity.error)
                .accessibilityHidden(true)
            Text(Self.title)
                .font(VoiceMuxFont.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("failure.title")
            Text(message)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                if let onBackToHome {
                    Button(Self.backToHome, action: onBackToHome)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("failure.home")
                }
                Button(copied ? "Copied" : Self.copyDetails) {
                    UIPasteboard.general.string = details
                    copied = true
                }
                .accessibilityIdentifier("failure.copy")
            }
        }
        .padding(24)
        .frame(maxWidth: 420)
    }
}
