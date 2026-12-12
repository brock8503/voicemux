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
}
