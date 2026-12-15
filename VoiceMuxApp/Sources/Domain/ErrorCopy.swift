import Foundation

/// The words for a failure, so it reads the same wherever it shows: the terminal's repair panel, the server page,
/// the add-server alert and the status pills.
///
/// `title` says what happened, short enough for the panel's one-line title, so it doesn't name the server (each
/// surface already does); `fix` says what to do about it, in a sentence; `status` is the pill's word or two. A
/// surface with room for one line only shows `sentence`.
struct ErrorCopy: Equatable, Sendable {
    let title: String
    let fix: String
    let status: String

    var sentence: String { "\(title). \(fix)" }

    /// The verb for another go at what failed.
    static let tryAgain = "Try Again"
    /// The action that opens Edit Server on a backend's path.
    static let setPath = "Set Path"
    /// The action that opens Edit Server on the saved credentials.
    static let updateCredentials = "Update Credentials"

    static let hostKeyStatus = "Host Key"
    /// Home's row for a server whose key changed since it was trusted, and for one whose key isn't trusted yet.
    static let hostKeyChangedStatus = "Key Changed"
    static let hostKeyNewStatus = "Check Key"
    /// Home's row for a server that couldn't be checked for a reason that has no words of its own.
    static let notCheckedStatus = "Not Checked"

    /// Nothing answered at the server's address.
    static let unreachable = ErrorCopy(
        title: "Can’t reach the server",
        fix: "Check the address, port, network or VPN.",
        status: "Can’t Reach"
    )

    /// After `unreachable`'s fix on the terminal's card: the session on screen is tried again by itself.
    static let keepsTrying = "VoiceMux keeps trying."

    /// After `unreachable`'s fix, for a server on the local network: iOS blocks it until the user allows that.
    static let localNetworkHint = "On your home network? Allow Local Network for VoiceMux in Settings."

    /// Nothing answered and the phone has no usable network.
    static let offline = ErrorCopy(
        title: "You’re offline",
        fix: "VoiceMux reconnects when you’re back online.",
        status: "Offline"
    )

    /// The server turned down the saved credentials.
    static let credentialsRejected = ErrorCopy(
        title: "Sign-in refused",
        fix: "Update the saved credentials to connect.",
        status: "Sign-in Refused"
    )

    /// The server turned down the credentials of a server being added, before they're saved.
    static let newCredentialsRejected = ErrorCopy(
        title: credentialsRejected.title,
        fix: "Check the user and the password or key.",
        status: credentialsRejected.status
    )

    /// What's wrong with the backend's program on the server, as running it found.
    static func backend(_ problem: BackendProblem, _ backend: SessionBackend) -> ErrorCopy {
        let name = backend.displayName
        let status = backendStatus(problem, backend)
        return switch problem {
        case .notFound:
            ErrorCopy(title: "\(name) isn’t on the server", fix: "Install it, or set its path.", status: status)
        case .notAtPath(let path):
            ErrorCopy(title: "Can’t run \(name)", fix: "Nothing at \(path) runs. Check its path.", status: status)
        case .couldNotStart:
            ErrorCopy(title: "Couldn’t start \(name)", fix: "Check its path.", status: status)
        case .failed:
            ErrorCopy(title: "\(name) stopped", fix: "Try again.", status: status)
        case .unsupportedVersion(let version):
            ErrorCopy(
                title: "\(name) \(version) is too old",
                fix: "VoiceMux needs \(backend.minimumSupportedVersion) or later.",
                status: status
            )
        }
    }

    static func backendStatus(_ problem: BackendProblem, _ backend: SessionBackend) -> String {
        let name = backend.displayName
        return switch problem {
        case .notFound, .notAtPath: "\(name) Missing"
        case .couldNotStart, .failed: "\(name) Error"
        case .unsupportedVersion: "\(name) Too Old"
        }
    }

    /// The connection to the server closed under the session.
    static let connectionLost = ErrorCopy(
        title: "Lost the connection",
        fix: "Reconnect to open the session again.",
        status: "Disconnected"
    )

    /// The session stopped working for a reason on this side, not the server's.
    static let sessionLost = ErrorCopy(
        title: "Lost the session", fix: "Reconnect to open it again.", status: "Disconnected"
    )

    /// A connection that failed some other way while a server was added.
    static let couldNotConnect = ErrorCopy(title: "Couldn’t connect", fix: "Try again.", status: "Disconnected")

    /// The words for reviewing a server's host key: on the repair panel, the server page and the alerts that ask to
    /// trust it.
    struct HostKey: Equatable, Sendable {
        let title: String
        /// Above the fingerprint, or, with no key to show, why it can't be trusted.
        let message: String
        /// The action that trusts the key; nil when there is no key to trust.
        let trust: String?

        init(_ challenge: SSHHostKeyTrustChallenge) {
            let host = challenge.displayHost
            let canTrust = challenge.receivedKeyFingerprint != nil
            switch challenge.kind {
            case .unknown:
                title = "Check this server’s key"
                message = canTrust
                    ? "First connection to \(host). Trust it only if this fingerprint matches the server."
                    : Self.unreadable(host: host)
                trust = canTrust ? "Trust Server" : nil
            case .changed:
                title = "This server’s key has changed"
                message = canTrust
                    ? "\(host) has a different key than last time. Trust it only if you expected this."
                    : Self.unreadable(host: host)
                trust = canTrust ? "Trust New Key" : nil
            }
        }

        /// What the server page's row says under the title: nothing on the server is checked until the key is
        /// reviewed.
        static let reviewLine = "VoiceMux won’t connect until you review it."

        private static func unreadable(host: String) -> String {
            "VoiceMux couldn’t read the key \(host) offered, so it can’t be trusted."
        }
    }
}
