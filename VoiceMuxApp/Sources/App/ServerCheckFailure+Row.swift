/// How the server page shows a failed check: its glyph, how bad it is, and whether its fix is in Edit Server.
extension ServerCheckFailure {
    var systemImage: String {
        switch self {
        case .authentication: "lock.trianglebadge.exclamationmark"
        case .offline: "wifi.slash"
        case .unreachable: "network.slash"
        case .other: "exclamationmark.triangle"
        }
    }

    /// Offline only waits for the network; the rest don't work until something changes.
    var severity: ErrorSeverity { self == .offline ? .warning : .error }

    /// Turned-down credentials are fixed in Edit Server; everything else by another try.
    var opensEditServer: Bool { self == .authentication }

    /// The Notice's title: what happened, in the words the terminal's panel uses.
    var noticeTitle: String {
        switch self {
        case .unreachable: ErrorCopy.unreachable.title
        case .offline: ErrorCopy.offline.title
        case .authentication: ErrorCopy.credentialsRejected.title
        case .other: "Couldn’t check this server"
        }
    }

    /// The Notice's line: what to do about it.
    var noticeLine: String {
        switch self {
        case .unreachable: ErrorCopy.unreachable.fix
        case .offline: "This server can’t be checked until you’re back online."
        case .authentication: ErrorCopy.credentialsRejected.fix
        case .other: "Its other sessions aren’t listed."
        }
    }
}
