import Foundation

/// What the panel over a session that couldn't open, or stopped, says and offers.
struct GhosttyRepairPanelContent: Equatable {
    struct Action: Equatable {
        enum Kind: Equatable {
            case cancel
            case trustHostKey
            case updateCredentials
            case retry
            case editServer
            case reconnect
            case close
            case restart
            /// The app's page in Settings, where Local Network is allowed.
            case openSettings
        }

        let kind: Kind
        let title: String
        let systemImage: String
        let accessibilityIdentifier: String
        var isPrimary = false
    }

    let title: String
    /// The glyph beside the title, naming the kind of problem at a glance.
    let systemImage: String
    let message: String
    /// The server's own words.
    let detail: String?
    /// The key the server offered, to compare before trusting it.
    let hostKey: String?
    let actions: [Action]
    /// The glyph's and the edge's colour.
    let severity: ErrorSeverity

    /// `serverName` is the server's name in VoiceMux; `serverIsOnLocalNetwork` says its address is one iOS reaches
    /// only once Local Network is allowed (`LocalNetworkHost`).
    init(
        reason: TerminalDisconnectReason?, sessionName: String, serverName: String, serverIsOnLocalNetwork: Bool = false
    ) {
        detail = reason?.detail
        severity = reason?.severity ?? .error
        hostKey = reason?.hostKeyChallenge.flatMap(Self.hostKey)

        if let challenge = reason?.hostKeyChallenge {
            let copy = ErrorCopy.HostKey(challenge)
            title = copy.title
            systemImage = challenge.kind == .unknown ? "checkmark.shield" : "exclamationmark.shield"
            message = copy.message
            let trust = copy.trust.map {
                Action(
                    kind: .trustHostKey,
                    title: $0,
                    systemImage: "checkmark.shield",
                    accessibilityIdentifier: "terminal.status.hostKey.updateTrust",
                    isPrimary: true
                )
            }
            actions = [Self.cancel] + (trust.map { [$0] } ?? [])
            return
        }

        switch reason?.kind {
        case .authentication:
            let copy = ErrorCopy.credentialsRejected
            title = copy.title
            systemImage = "lock.trianglebadge.exclamationmark"
            message = copy.fix
            actions = [Action(
                kind: .updateCredentials,
                title: ErrorCopy.updateCredentials,
                systemImage: "key",
                accessibilityIdentifier: "terminal.status.auth.updateCredentials",
                isPrimary: true
            )]
        case .verificationExpired:
            title = "Verification Expired"
            systemImage = "clock.badge.exclamationmark"
            message = "Tailscale verification wasn't completed in time."
            actions = [Self.retry("verificationExpired")]
        case .serverUnreachable where reason?.isOffline == true:
            title = ErrorCopy.offline.title
            systemImage = "wifi.slash"
            message = ErrorCopy.offline.fix
            // The server's settings aren't the problem, so Edit Server isn't offered.
            actions = [Self.retry("unreachable")]
        case .serverUnreachable:
            let copy = ErrorCopy.unreachable
            title = copy.title
            systemImage = "network.slash"
            // A refused Local Network permission looks like nothing answering: for a server on it, say how to allow
            // it, as the server page does.
            message = serverIsOnLocalNetwork
                ? "\(copy.fix) \(ErrorCopy.keepsTrying) \(ErrorCopy.localNetworkHint)"
                : "\(copy.fix) \(ErrorCopy.keepsTrying)"
            actions = [Self.retry("unreachable"), Self.editServer("unreachable")]
                + (serverIsOnLocalNetwork ? [Self.openSettings] : [])
        case .backendUnavailable(let backend):
            let copy = reason?.backendProblem.map { ErrorCopy.backend($0, backend) }
            title = copy?.title ?? "\(backend.displayName) Unavailable"
            systemImage = "terminal"
            message = copy?.fix ?? reason?.message ?? ""
            actions = [Self.retry(backend.rawValue), Self.editServer(backend.rawValue, title: ErrorCopy.setPath)]
        case .sessionEnded:
            title = "Session Ended"
            systemImage = "stop.circle"
            message = "\(sessionName) is no longer running on \(serverName)."
            actions = [
                Action(
                    kind: .close,
                    title: "Close",
                    systemImage: "xmark",
                    accessibilityIdentifier: "terminal.status.sessionEnded.close",
                    isPrimary: true
                ),
                Action(
                    kind: .restart,
                    title: "Restart",
                    systemImage: "arrow.clockwise",
                    accessibilityIdentifier: "terminal.status.sessionEnded.restart"
                ),
            ]
        case .remoteExit:
            title = ErrorCopy.sessionLost.title
            systemImage = "bolt.horizontal.circle"
            message = reason?.message ?? ""
            actions = [Self.reconnect]
        case .transportIO:
            let copy = ErrorCopy.connectionLost
            title = copy.title
            systemImage = "bolt.horizontal.circle"
            message = copy.fix
            actions = [Self.reconnect]
        case .hostKey:
            // Without a challenge: the key couldn't be read, or its trust changed while connecting. Reconnecting
            // asks again when there's a key to review.
            title = ErrorCopy.connectionLost.title
            systemImage = "bolt.horizontal.circle"
            message = "VoiceMux couldn’t verify this server’s key."
            actions = [Self.reconnect]
        case .profile, .runtime, .userClosed, .unknown, nil:
            let copy = ErrorCopy.sessionLost
            title = copy.title
            systemImage = "bolt.horizontal.circle"
            message = copy.fix
            actions = [Self.reconnect]
        }
    }

    private static func hostKey(_ challenge: SSHHostKeyTrustChallenge) -> String? {
        challenge.receivedKeyFingerprint.map { "\(challenge.receivedKeyType) \($0)" }
    }

    private static let cancel = Action(
        kind: .cancel,
        title: "Cancel",
        systemImage: "xmark",
        accessibilityIdentifier: "terminal.status.hostKey.cancel"
    )

    private static let reconnect = Action(
        kind: .reconnect,
        title: "Reconnect",
        systemImage: "arrow.clockwise",
        accessibilityIdentifier: "terminal.status.reconnect",
        isPrimary: true
    )

    private static func retry(_ identifierKind: String) -> Action {
        Action(
            kind: .retry,
            title: ErrorCopy.tryAgain,
            systemImage: "arrow.clockwise",
            accessibilityIdentifier: "terminal.status.\(identifierKind).retry",
            isPrimary: true
        )
    }

    private static let openSettings = Action(
        kind: .openSettings,
        title: "Open Settings",
        systemImage: "gear",
        accessibilityIdentifier: "terminal.status.unreachable.settings"
    )

    private static func editServer(_ identifierKind: String, title: String = "Edit Server") -> Action {
        Action(
            kind: .editServer,
            title: title,
            systemImage: "slider.horizontal.3",
            accessibilityIdentifier: "terminal.status.\(identifierKind).editServer"
        )
    }
}
