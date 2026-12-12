import SwiftUI

/// What Home's row says about a server whose sessions couldn't be listed: a dot in the severity's colour and a word
/// or two, from the same words as the server page and the terminal's panel (`ErrorCopy`). Nil while it's fine or
/// still being checked.
struct ServerRowStatus: Equatable {
    let severity: ErrorSeverity
    let short: String

    static func status(for discovery: ServerSessionDiscovery) -> ServerRowStatus? {
        if let challenge = discovery.hostKeyChallenge {
            return challenge.kind == .changed
                ? ServerRowStatus(severity: .error, short: ErrorCopy.hostKeyChangedStatus)
                : ServerRowStatus(severity: .warning, short: ErrorCopy.hostKeyNewStatus)
        }
        let tmux = discovery.tmux
        guard tmux.phase == .failed else { return nil }
        if let problem = tmux.problem {
            let severity: ErrorSeverity = problem == .notFound ? .warning : .error
            return ServerRowStatus(severity: severity, short: ErrorCopy.backendStatus(problem, .tmux))
        }
        return switch tmux.failure ?? .other {
        case .unreachable: ServerRowStatus(severity: .error, short: ErrorCopy.unreachable.status)
        case .offline: ServerRowStatus(severity: .warning, short: ErrorCopy.offline.status)
        case .authentication: ServerRowStatus(severity: .error, short: ErrorCopy.credentialsRejected.status)
        case .other: ServerRowStatus(severity: .warning, short: ErrorCopy.notCheckedStatus)
        }
    }
}

/// An 8 pt dot in the severity's colour, then the status in footnote, in that colour for words.
struct ServerStatusBadge: View {
    let status: ServerRowStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.severity)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(status.short)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(status.severity.text)
                .voicemuxRowLineLimit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("library.server.status")
    }
}
