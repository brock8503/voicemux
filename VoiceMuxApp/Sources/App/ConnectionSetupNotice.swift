import SwiftUI

/// What a server form says at its top, as a `VoiceMuxNotice`, with the form kept: why saving failed, or that the
/// form opened because a saved credential is gone. A host key to trust stays an alert: it is a decision.
struct ConnectionSetupNotice: Equatable {
    let severity: ErrorSeverity
    let systemImage: String
    let title: String
    let line: String
    /// Another go at saving the form as it stands; a missing credential needs typing first.
    let offersTryAgain: Bool

    init?(
        issue: VoiceMuxRootModel.ConnectionSetupState.SubmissionIssue?,
        mode: VoiceMuxRootModel.SetupMode,
        draft: TmuxConnectionDraft
    ) {
        let failedTitle = if case .newServer = mode { "Couldn’t add the server" } else { "Couldn’t save the server" }
        switch issue {
        case .verificationFailed(let message):
            self.init(.error, "exclamationmark.octagon.fill", failedTitle, message, offersTryAgain: true)
        case .saveFailed:
            self.init(
                .error, "exclamationmark.octagon.fill", failedTitle, "Your details are still here. Try again.",
                offersTryAgain: true
            )
        case .credentialMissing:
            let isKey = draft.authenticationKind == .privateKey
            self.init(
                .warning, "key.slash",
                "The saved \(isKey ? "key" : "password") for \(draft.displayName) is missing",
                isKey ? "Add it again to connect." : "Enter it to connect.",
                offersTryAgain: false
            )
        case .hostKeyTrustRequired, nil:
            return nil
        }
    }

    private init(
        _ severity: ErrorSeverity, _ systemImage: String, _ title: String, _ line: String, offersTryAgain: Bool
    ) {
        self.severity = severity
        self.systemImage = systemImage
        self.title = title
        self.line = line
        self.offersTryAgain = offersTryAgain
    }
}

extension ErrorSeverity: Equatable {}

extension ConnectionSetupView {
    static let noticeRowID = "connection.notice"

    /// The form's notice as its first section, standing alone, with Try Again where saving can go again.
    @ViewBuilder
    func noticeSection(_ notice: ConnectionSetupNotice) -> some View {
        Section {
            VoiceMuxNotice(
                severity: notice.severity,
                systemImage: notice.systemImage,
                title: notice.title,
                line: notice.line,
                actions: notice.offersTryAgain
                    ? [.init(title: ErrorCopy.tryAgain, identifier: "connection.notice.retry") { onConnect() }]
                    : [],
                onDismiss: onDismissNotice,
                identifier: Self.noticeRowID
            )
            .noticeListRow(standsAlone: true)
            .id(Self.noticeRowID)
        }
    }
}
