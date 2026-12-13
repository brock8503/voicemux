import SwiftUI

/// The Screenshot section with no screenshot: a warning that the screen couldn't be taken when the sheet opened,
/// or, once one was removed, just that there is none. Taking it again isn't possible from here, as the screen
/// behind the sheet is gone, so the warning has no action; the report can go without it.
struct FeedbackScreenshotMissing: View {
    let snapshotFailed: Bool

    static let failedTitle = "Couldn’t take a screenshot."
    static let failedLine = "The report can go without one."
    static let shareFailed = "Couldn’t add the screenshot and logs"
    static let markupFailed = "Couldn’t open Mark Up"

    var body: some View {
        if snapshotFailed {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.failedTitle)
                        .foregroundStyle(.primary)
                    Text(Self.failedLine)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: ErrorSeverity.warning.systemImage)
                    .foregroundStyle(ErrorSeverity.warning)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Warning: \(Self.failedTitle) \(Self.failedLine)")
            .accessibilityIdentifier("feedback.screenshot.failed")
        } else {
            Text("No screenshot.")
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
    }

    /// A Share or Mark Up tap that failed: a toast over the sheet, with Try Again.
    static func postFailure(_ message: String, tryAgain: @escaping @MainActor () -> Void) {
        VoiceMuxToastQueue.shared.post(.error, message, action: .init(title: ErrorCopy.tryAgain, run: tryAgain))
    }
}
