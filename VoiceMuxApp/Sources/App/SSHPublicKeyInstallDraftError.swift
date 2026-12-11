import Foundation

enum SSHPublicKeyInstallDraftError: Error, Equatable, LocalizedError {
    case invalidHost
    case invalidPort
    case invalidUsername
    case invalidPrivateKey

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            "IP or hostname is required."
        case .invalidPort:
            "Port must be a number from 1 to 65535."
        case .invalidUsername:
            "Username is required."
        case .invalidPrivateKey:
            "Import a valid OpenSSH private key."
        }
    }
}
