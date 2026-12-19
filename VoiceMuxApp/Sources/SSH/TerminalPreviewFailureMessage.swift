@preconcurrency import Citadel
import Foundation

/// What a preview that failed to load says: the server's SFTP refusal in words, not Citadel's raw status error.
enum TerminalPreviewFailureMessage {
    static let generic = "Couldn't open this file."

    /// The message for `error`, logging what went wrong (the SFTP status, or the error's type), never the path.
    static func text(for error: Error) -> String {
        if let status = error as? SFTPMessage.Status {
            VoiceMuxLog.info(.ui, "preview.failed", ["sftpStatus": status.errorCode.rawValue])
            return text(forSFTPStatus: status.errorCode.rawValue)
        }
        // A failure of our own says what happened in words already.
        if error is LocalizedError {
            VoiceMuxLog.info(.ui, "preview.failed", ["error": String(describing: type(of: error))])
            return error.localizedDescription
        }
        let nsError = error as NSError
        VoiceMuxLog.info(.ui, "preview.failed", ["domain": nsError.domain, "code": nsError.code])
        return generic
    }

    /// The message for an SFTP status code (`SSH_FX_*`).
    static func text(forSFTPStatus code: UInt32) -> String {
        switch code {
        case SFTPStatusCode.noSuchFile.rawValue: "No such file on the server."
        case SFTPStatusCode.permissionDenied.rawValue: "You don't have permission to open this file."
        case SFTPStatusCode.noConnection.rawValue, SFTPStatusCode.connectionLost.rawValue:
            "The connection to the server was lost."
        default: generic
        }
    }
}
