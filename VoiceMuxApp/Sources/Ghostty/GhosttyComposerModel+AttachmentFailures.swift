import Foundation

// What a failed send says, and the log line it leaves: the error's kind, never a file name or the draft.
extension GhosttyComposerModel {
    /// Building the transfer failed (`error`) as the attachments weren't ready: the line under the draft.
    func attachmentsNotReady(_ attachments: [GhosttyPendingAttachment], error: any Error) -> String {
        VoiceMuxLog.error(.terminal, "composer.attachmentJobFailed", ["attachments": attachments.count], error: error)
        return attachmentPreparationMessage(for: attachments)
    }

    /// Why the attachments can't go yet.
    func attachmentPreparationMessage(for attachments: [GhosttyPendingAttachment]) -> String {
        if attachments.contains(where: \.didFailPreparingTransferSource) {
            return "An attachment couldn’t load. Retry or remove it."
        }
        if attachments.contains(where: \.isPreparingTransferSource) {
            return "An attachment is still preparing."
        }
        return "An attachment isn’t ready yet."
    }

    /// The upload failed (`error`): the line under the draft.
    func attachmentSendFailed(_ error: any Error) -> String {
        if case .cancelled? = error as? GhosttyAttachmentTransferError {
            VoiceMuxLog.info(.terminal, "composer.attachmentSendCancelled")
        } else {
            VoiceMuxLog.error(.terminal, "composer.attachmentSendFailed", error: error)
        }
        guard let transferError = error as? GhosttyAttachmentTransferError else {
            return "Couldn’t send the attachment."
        }

        switch transferError {
        case .noSources, .localSourceUnavailable:
            return "An attachment isn’t ready yet."
        case .securityScopedSourceUnavailable:
            return "Choose the file again to send it."
        case .remoteDirectoryCreationFailed, .uploadFailed, .remoteRenameFailed:
            return "Server couldn’t save the attachment."
        case .remoteOperationTimedOut:
            return "Upload stalled. Check network or VPN."
        case .remotePathResolutionFailed:
            return "Couldn’t start the upload. Try again."
        case .cancelled:
            return "Upload canceled."
        case .terminalInsertionFailed:
            return "Couldn’t send the attachment."
        }
    }

    /// The pane wouldn't take the paste: the message stays in the draft.
    func pasteWasRejected() {
        VoiceMuxLog.error(.terminal, "composer.pasteRejected")
        toasts.post(.error, "Couldn’t send. Message kept.")
    }
}
