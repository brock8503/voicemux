import Combine
import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct GhosttyPhotoPickerTransfer: Transferable, Sendable {
    let stagedURL: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { receivedFile in
            let stagedURL = try await GhosttyAttachmentStagingStore.stageFileURL(
                receivedFile.file
            )
            return GhosttyPhotoPickerTransfer(stagedURL: stagedURL)
        }
    }
}

/// A video from the library, received as its original file and staged as it is: it is never re-encoded.
private struct GhosttyVideoPickerTransfer: Transferable, Sendable {
    let stagedURL: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { receivedFile in
            let stagedURL = try await GhosttyAttachmentStagingStore.stageFileURL(
                receivedFile.file
            )
            return GhosttyVideoPickerTransfer(stagedURL: stagedURL)
        }
    }
}

@MainActor
struct GhosttyComposerSubmissionDestination {
    let workspaceID: UUID
    let surfaceID: UUID
    /// Recognition hint for the half-delivered status, quoting the same
    /// names the switcher and windows sheet display. Nil when unavailable.
    let destinationLabel: String?
    let makeAttachmentTransferService: @Sendable () -> any GhosttyAttachmentTransferService
    let prepareTerminalInput: () -> Void
    let sendPaste: (String) async -> Bool
    let sendEnter: () async -> Bool
    /// The session, window and pane it goes to, for the composer history.
    var historyPath: [String] = []

    nonisolated static func label(sessionName: String?, windowName: String?) -> String? {
        let parts = [sessionName, windowName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return clampedMiddle(parts.joined(separator: ": "), maxLength: 15)
    }

    private nonisolated static func clampedMiddle(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let keep = maxLength - 1
        let head = text.prefix((keep + 1) / 2)
        let tail = text.suffix(keep / 2)
        return "\(head)…\(tail)"
    }
}

@MainActor
final class GhosttyComposerModel: ObservableObject {
    private struct AttachmentTransferState {
        let uploadCount: Int
        var progress: GhosttyAttachmentTransferProgress?
    }

    private enum AttachmentPreparationSource {
        case photo(PhotosPickerItem)
        case video(loadStagedFile: @Sendable () async throws -> URL?)
        case capturedPhoto(UIImage)
        case pictureFile(GhosttySecurityScopedAttachmentFile)
        case pastedFile(URL)
        case pastedImage(GhosttyAttachmentPasteboardSnapshot.PastedImage)
    }

    private struct AttachmentPreparationJob {
        let source: AttachmentPreparationSource
        let attemptID: UUID
        var task: Task<Void, Never>?
    }

    private static var pasteSettlementDelay: Duration { .milliseconds(150) }
    private nonisolated static let capturedPhotoContentType = UTType.jpeg

    @Published var isPresented = false {
        didSet {
            guard isPresented != oldValue else { return }
            VoiceMuxLog.info(.ui, isPresented ? "composer.opened" : "composer.closed")
        }
    }
    @Published var draft = "" {
        didSet {
            // Editing dismisses stale status. This lives on the model because
            // the screen does not re-evaluate on draft changes.
            guard oldValue != draft else { return }
            clearStatusMessage()
            if draft.isEmpty, isHeldInput { isHeldInput = false }
            if draft.isEmpty { usedDictation = false }
        }
    }
    /// The draft holds what was typed into the terminal while it reconnected, which the compose bar marks. It
    /// ends once the draft is emptied, by an edit, the clear button or a send, or the composer is closed.
    @Published private(set) var isHeldInput = false
    /// Whether dictation wrote into the draft since it was last empty, for its history entry.
    private(set) var usedDictation = false
    @Published var attachments: [GhosttyPendingAttachment] = []
    /// How many photos the draft has named, so a removed photo's number is never given to another photo. It starts
    /// again once the draft holds no photo.
    private var photosNamed = 0
    /// The same for videos, which are numbered apart from photos.
    private var videosNamed = 0
    /// An attachment that isn't ready, under the draft; a failed send or dictation is a toast (`toasts`).
    @Published var statusMessage: String?
    let toasts: VoiceMuxToastQueue
    var dictationFailure: String?
    @Published private(set) var isSubmitting = false
    @Published private var attachmentTransferState: AttachmentTransferState?

    let dictationController: GhosttyComposerDictationController

    private var submissionController = GhosttyComposerSubmissionController()
    private var attachmentPreparationJobs: [
        GhosttyPendingAttachment.ID: AttachmentPreparationJob
    ] = [:]
    private var submissionTask: Task<Void, Never>?
    private var dictationObservation: AnyCancellable?
    /// Where each message is kept before its send (`ComposerHistoryStore`).
    private let history: (any ComposerHistoryRecording)?
    /// The history entry of the message being sent.
    private var historyEntryID: UUID?

    init(
        dictationController: GhosttyComposerDictationController =
            GhosttyComposerDictationController.makeDefault(),
        history: (any ComposerHistoryRecording)? = ComposerHistoryStore.shared,
        toasts: VoiceMuxToastQueue = .shared
    ) {
        self.dictationController = dictationController
        self.history = history
        self.toasts = toasts
        dictationObservation = dictationController.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    // Not `isolated deinit`: below iOS 26 that goes through Swift's back-deploy shim
    // (swift_task_deinitOnExecutorMainActorBackDeploy), which frees a pointer it never allocated on the
    // iOS 26 runtime and aborts. The model is only ever released on the main thread.
    deinit {
        MainActor.assumeIsolated {
            submissionTask?.cancel()
            for job in attachmentPreparationJobs.values {
                job.task?.cancel()
            }
            GhosttyAttachmentStagingStore.cleanup(attachments)
        }
    }

    var snapshot: GhosttyComposerSessionState {
        GhosttyComposerSessionState(draft: draft, attachments: attachments)
    }

    var hasContent: Bool {
        snapshot.hasContent
    }

    var areAttachmentsReady: Bool {
        snapshot.areAttachmentsReady
    }

    var attachmentTransferUploadCount: Int {
        attachmentTransferState?.uploadCount ?? 0
    }

    var attachmentTransferProgress: GhosttyAttachmentTransferProgress? {
        attachmentTransferState?.progress
    }

    /// Clears the status message without firing `objectWillChange` when it
    /// is already nil. Draft edits clear status on every keystroke, so an
    /// unconditional write would invalidate every subscriber twice per key.
    func clearStatusMessage() {
        guard statusMessage != nil else { return }
        statusMessage = nil
    }

    func open() {
        statusMessage = nil
        dictationController.prepare(.composerOpened)
        isPresented = true
    }

    func close() {
        statusMessage = nil
        isPresented = false
        isHeldInput = false
    }

    /// Offers what was typed while the terminal reconnected as a draft to send, after any draft already written.
    /// Nothing is sent until the user sends it.
    func offerHeldInput(_ text: String) {
        guard !text.isEmpty else { return }
        draft = draft.isEmpty ? text : draft + " " + text
        isHeldInput = true
        open()
    }

    /// The field's selection in `draft`, in UTF-16 offsets, as the field last reported it; nil until the field has
    /// had the keyboard. Not published: the field reports it on every caret move.
    var draftSelection: NSRange?
    /// The draft an insert produced and the caret after its text, for the field to show once it shows that draft.
    private var insertedCaret: (draft: String, caret: NSRange)?

    /// Puts `text` at the field's caret, replacing what is selected, and opens the composer; with no caret known,
    /// or one the draft no longer reaches, at the end of the draft. Nothing is sent.
    func insert(_ text: String) {
        guard !text.isEmpty else { return }
        let current = draft as NSString
        let range = draftSelection.flatMap { NSMaxRange($0) <= current.length ? $0 : nil }
            ?? NSRange(location: current.length, length: 0)
        let caret = NSRange(location: range.location + (text as NSString).length, length: 0)
        let updated = current.replacingCharacters(in: range, with: text)
        draftSelection = caret
        insertedCaret = (updated, caret)
        draft = updated
        open()
    }

    /// Where the field puts its caret on showing `shownDraft` in place of what it held: after an insert's text
    /// when `shownDraft` is what that insert produced, otherwise nil, for the end of the draft.
    func caretAfterInsert(showing shownDraft: String) -> NSRange? {
        guard let insertedCaret, insertedCaret.draft == shownDraft else { return nil }
        return insertedCaret.caret
    }

    /// Set while the agent's voice conversation has the microphone, so dictation never opens a second one.
    @Published var isDictationBlocked = false

    var isDictating: Bool { dictationController.phase.isActive }

    func startDictation() {
        guard !isDictationBlocked, dictationController.phase == .idle else { return }
        dictationFailure.map(toasts.dismiss(ifShowing:))
        dictationController.start(
            draft: draft,
            onTranscript: { [weak self] transcript in
                self?.draft = transcript
                self?.usedDictation = true
            },
            onFailure: { [weak self] in self?.dictationFailed($0) }
        )
    }

    func cancelDictation() {
        dictationController.cancel()
    }

    func finishDictation() {
        GhosttyRuntimeTrace.perf("composer.dictation.stopTapped")
        dictationController.finish()
    }

    /// Finishes dictation, keeping what was heard in the draft, and returns once the microphone is let go.
    func finishDictation() async {
        await withCheckedContinuation { continuation in
            dictationController.finishReleasingMicrophone { continuation.resume() }
        }
    }

    func stopDictationImmediately() {
        dictationController.stopImmediately()
    }

    /// Each add below also prepares `transferService`, the server the attachment will be sent to, so Send doesn't
    /// wait for its connection.
    @discardableResult
    func addPhotoSelections(
        _ items: [PhotosPickerItem],
        preparing transferService: any GhosttyAttachmentTransferService
    ) -> Bool {
        addPickedMedia(
            items.map { item in
                guard GhosttyPendingAttachment.mediaKind(item.supportedContentTypes) == .video else {
                    return .photo(item)
                }
                return .video(contentTypes: item.supportedContentTypes) {
                    try await item.loadTransferable(type: GhosttyVideoPickerTransfer.self)?.stagedURL
                }
            },
            preparing: transferService
        )
    }

    /// What was picked in the photo library. A video is loaded by `loadStagedFile`, which stages its original file.
    enum PickedMedia {
        case photo(PhotosPickerItem)
        case video(contentTypes: [UTType], loadStagedFile: @Sendable () async throws -> URL?)

        var contentTypes: [UTType] {
            switch self {
            case .photo(let item): item.supportedContentTypes
            case .video(let contentTypes, _): contentTypes
            }
        }
    }

    /// Photos and videos picked in the library, in the order picked. Anything that is neither is left out.
    @discardableResult
    func addPickedMedia(
        _ media: [PickedMedia],
        preparing transferService: any GhosttyAttachmentTransferService
    ) -> Bool {
        let media = media.filter { [.photo, .video].contains(GhosttyPendingAttachment.mediaKind($0.contentTypes)) }
        let pendingAttachments = appendPhotoPlaceholders(contentTypes: media.map(\.contentTypes))
        guard !pendingAttachments.isEmpty else { return false }

        prepareTransfer(transferService)
        for (picked, attachment) in zip(media, pendingAttachments) {
            switch picked {
            case .photo(let item):
                beginAttachmentPreparation(attachment.id, from: .photo(item))
            case .video(_, let loadStagedFile):
                beginAttachmentPreparation(attachment.id, from: .video(loadStagedFile: loadStagedFile))
            }
        }
        return true
    }

    /// A photo just taken with the camera. It joins the draft as a photo like one picked from the library.
    func addCapturedPhoto(
        _ image: UIImage,
        preparing transferService: any GhosttyAttachmentTransferService
    ) {
        guard let attachment = appendPhotoPlaceholders(contentTypes: [[Self.capturedPhotoContentType]]).first else {
            return
        }
        prepareTransfer(transferService)
        beginAttachmentPreparation(attachment.id, from: .capturedPhoto(image))
    }

    private func appendPhotoPlaceholders(contentTypes: [[UTType]]) -> [GhosttyPendingAttachment] {
        if !attachments.contains(where: { $0.kind == .photo }) {
            photosNamed = 0
        }
        if !attachments.contains(where: { $0.kind == .video }) {
            videosNamed = 0
        }
        let pendingAttachments = GhosttyPendingAttachment.mediaSelections(
            contentTypes: contentTypes,
            photosAlreadyNamed: photosNamed,
            videosAlreadyNamed: videosNamed
        )
        guard !pendingAttachments.isEmpty else { return [] }

        let addedPhotos = pendingAttachments.filter { $0.kind == .photo }.count
        let addedVideos = pendingAttachments.count - addedPhotos
        photosNamed += addedPhotos
        videosNamed += addedVideos
        attachments = attachments.map { attachment in
            var attachment = attachment
            if addedPhotos > 0 { attachment = attachment.numberedAsFirstPhoto() }
            if addedVideos > 0 { attachment = attachment.numberedAsFirstVideo() }
            return attachment
        } + pendingAttachments
        statusMessage = nil
        return pendingAttachments
    }

    /// Files picked in Files. A picture among them is prepared and shown as a photo is, under its own name; any
    /// other file is sent as it is.
    @discardableResult
    func addSecurityScopedFiles(
        _ urls: [URL],
        preparing transferService: any GhosttyAttachmentTransferService
    ) async throws -> Bool {
        guard !urls.isEmpty else { return false }
        let picks = try await Task.detached(priority: .userInitiated) {
            try urls.map { url in
                let file = try GhosttySecurityScopedAttachmentFile.make(url: url)
                let isPicture = (try? file.withAccessibleURL(GhosttyAttachmentPhotoPreparation.isPicture(at:))) ?? false
                return (file: file, isPicture: isPicture)
            }
        }.value
        guard !picks.isEmpty else { return false }

        let added = picks.map { pick in
            pick.isPicture ? GhosttyPendingAttachment.picturePlaceholder(pick.file) : .securityScopedFile(pick.file)
        }
        attachments.append(contentsOf: added)
        statusMessage = nil
        prepareTransfer(transferService)
        for (pick, attachment) in zip(picks, added) where pick.isPicture {
            beginAttachmentPreparation(attachment.id, from: .pictureFile(pick.file))
        }
        return true
    }

    func addPastedImage(
        _ image: GhosttyAttachmentPasteboardSnapshot.PastedImage,
        preparing transferService: any GhosttyAttachmentTransferService
    ) {
        let attachment = GhosttyPendingAttachment.pasteboardImagePlaceholder()
        attachments.append(attachment)
        statusMessage = nil
        prepareTransfer(transferService)
        beginAttachmentPreparation(attachment.id, from: .pastedImage(image))
    }

    func addPastedFile(
        _ url: URL,
        preparing transferService: any GhosttyAttachmentTransferService
    ) {
        let filename = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let placeholder = GhosttyPendingAttachment(
            kind: .file,
            title: filename.isEmpty ? "File" : filename,
            detail: "Preparing…",
            preparationState: .preparing
        )
        attachments.append(placeholder)
        statusMessage = nil
        prepareTransfer(transferService)
        beginAttachmentPreparation(placeholder.id, from: .pastedFile(url))
    }

    private func prepareTransfer(_ transferService: any GhosttyAttachmentTransferService) {
        Task {
            await transferService.prepare()
        }
    }

    /// Empties the composer, text and attachments alike, as its clear button does. Not while a send is in flight,
    /// which owns what it took.
    func clearContent() {
        guard !isSubmitting else { return }
        for job in attachmentPreparationJobs.values { job.task?.cancel() }
        attachmentPreparationJobs.removeAll()
        GhosttyAttachmentStagingStore.cleanup(attachments)
        attachments = []
        draft = ""
        statusMessage = nil
    }

    func removeAttachment(_ id: GhosttyPendingAttachment.ID) {
        guard !isSubmitting,
              let index = attachments.firstIndex(where: { $0.id == id }) else {
            return
        }

        attachmentPreparationJobs.removeValue(forKey: id)?.task?.cancel()
        let attachment = attachments.remove(at: index)
        GhosttyAttachmentStagingStore.cleanup([attachment])
    }

    func retryAttachment(_ attachmentID: GhosttyPendingAttachment.ID) {
        guard let attachment = attachments.first(where: { $0.id == attachmentID }),
              attachment.didFailPreparingTransferSource,
              let source = attachmentPreparationJobs[attachmentID]?.source else {
            return
        }
        beginAttachmentPreparation(attachmentID, from: source)
    }

    /// Sends the draft and attachments to the pane, then Enter. With nothing written, Enter alone goes, as a
    /// terminal's empty line, and nothing is kept in the history; but not after dictation that heard nothing.
    func submit(to destination: GhosttyComposerSubmissionDestination, sendsEnterWhenEmpty: Bool = true) {
        guard !isSubmitting else { return }

        // Sent once the recognizer has finished the transcript, so the words still being finalized go with it.
        if dictationController.phase.isActive {
            dictationController.finish(afterTranscription: { [weak self] in
                self?.submit(to: destination, sendsEnterWhenEmpty: false)
            })
            return
        }

        let session = snapshot
        guard session.hasContent else {
            if sendsEnterWhenEmpty { submitEnter(to: destination) }
            return
        }
        guard session.areAttachmentsReady else {
            statusMessage = attachmentPreparationMessage(for: session.attachments)
            return
        }

        isSubmitting = true
        statusMessage = nil
        // Kept before anything is tried, so a send that fails or never finishes doesn't lose it.
        historyEntryID = history?.recordBeforeSend(
            session.draft,
            target: .terminal(
                label: destination.destinationLabel,
                path: destination.historyPath.isEmpty ? nil : destination.historyPath
            ),
            dictated: usedDictation
        )
        submissionTask = Task { @MainActor [weak self] in
            await self?.performSubmission(session, to: destination)
        }
    }

    /// Enter alone, as an empty draft sends it: the draft, attachments and history are left as they are.
    private func submitEnter(to destination: GhosttyComposerSubmissionDestination) {
        isSubmitting = true
        statusMessage = nil
        submissionTask = Task { @MainActor [weak self] in
            destination.prepareTerminalInput()
            let sent = await destination.sendEnter()
            guard let self else { return }
            self.isSubmitting = false
            self.submissionTask = nil
            if !sent {
                VoiceMuxLog.error(.terminal, "composer.emptyEnterFailed", error: ComposerEnterError.notSent)
                self.toasts.post(.error, "Couldn’t send Enter.")
            }
        }
    }

    enum ComposerEnterError: Error { case notSent }

    private func performSubmission(
        _ session: GhosttyComposerSessionState,
        to destination: GhosttyComposerSubmissionDestination
    ) async {
        let attachmentText: String
        if session.attachments.isEmpty {
            attachmentText = ""
        } else {
            let job: GhosttyAttachmentTransferJob
            do {
                job = try GhosttyAttachmentTransferJobBuilder.job(
                    workspaceID: destination.workspaceID,
                    attachments: session.attachments
                )
            } catch {
                finishBeforeDelivery(
                    status: attachmentPreparationMessage(for: session.attachments)
                )
                return
            }

            attachmentTransferState = AttachmentTransferState(
                uploadCount: job.uploadSourceCount,
                progress: nil
            )
            do {
                let service = destination.makeAttachmentTransferService()
                let result = try await service.transfer(job) { [weak self] progress in
                    await MainActor.run {
                        self?.attachmentTransferState?.progress = progress
                    }
                }
                attachmentText = GhosttyAttachmentTerminalInsertionFormatter.insertionText(
                    for: result
                )
            } catch {
                finishBeforeDelivery(status: attachmentSendFailureMessage(for: error))
                return
            }
            attachmentTransferState = nil
        }

        let message = GhosttyComposerMessageFormatter.message(
            draft: session.draft,
            attachmentText: attachmentText
        )
        guard !message.isEmpty else {
            finishBeforeDelivery(status: "Couldn’t send. Message kept.")
            return
        }

        destination.prepareTerminalInput()
        var controller = submissionController
        guard controller.beginSubmission(message) else {
            finishBeforeDelivery(status: nil)
            return
        }
        submissionController = controller

        let didPaste = await destination.sendPaste(message)
        guard didPaste else {
            finishDelivery(.pasteRejected, session: session, destination: destination)
            return
        }

        do {
            try await Task.sleep(for: Self.pasteSettlementDelay)
        } catch {
            finishDelivery(.pastedAwaitingSubmit, session: session, destination: destination)
            return
        }

        let result: GhosttyComposerSubmissionController.DraftResult =
            await destination.sendEnter() ? .submitted : .pastedAwaitingSubmit
        finishDelivery(result, session: session, destination: destination)
    }

    /// What a delivery's result means for the message's history entry: refused by the terminal, or not finished.
    static func historyOutcome(_ result: GhosttyComposerSubmissionController.DraftResult) -> ComposerHistoryOutcome {
        switch result {
        case .submitted: .sent
        case .pasteRejected: .rejected
        case .pastedAwaitingSubmit, .notStarted: .failed
        }
    }

    /// The draft once `sent` has gone: empty when nothing was added during the send, else what was added after
    /// it, which `offerHeldInput` joins with a space.
    static func draft(_ draft: String, afterSending sent: String) -> String {
        guard draft != sent else { return "" }
        guard draft.hasPrefix(sent) else { return draft }
        let rest = draft.dropFirst(sent.count)
        return String(rest.hasPrefix(" ") ? rest.dropFirst() : rest)
    }

    private func finishBeforeDelivery(status: String?) {
        history?.setOutcome(.failed, for: historyEntryID)
        historyEntryID = nil
        attachmentTransferState = nil
        submissionTask = nil
        isSubmitting = false
        statusMessage = nil
        if let status { toasts.post(.error, status) }
    }

    private func finishDelivery(
        _ proposedResult: GhosttyComposerSubmissionController.DraftResult,
        session: GhosttyComposerSessionState,
        destination: GhosttyComposerSubmissionDestination
    ) {
        var controller = submissionController
        let result = controller.finishSubmission(proposedResult)
        submissionController = controller
        history?.setOutcome(Self.historyOutcome(result), for: historyEntryID)
        historyEntryID = nil
        attachmentTransferState = nil
        submissionTask = nil
        isSubmitting = false

        if result.didDeliverDraft {
            // Only what was sent goes: a reconnect may have offered held input after it meanwhile.
            draft = Self.draft(draft, afterSending: session.draft)
            attachments.removeAll()
            GhosttyAttachmentStagingStore.cleanup(session.attachments)
        }

        switch result {
        case .notStarted:
            break
        case .pasteRejected:
            toasts.post(.error, "Couldn’t send. Message kept.")
        case .submitted:
            statusMessage = nil
        case .pastedAwaitingSubmit:
            couldNotFinishSending(to: destination.destinationLabel)
        }
    }

    private func beginAttachmentPreparation(
        _ attachmentID: GhosttyPendingAttachment.ID,
        from source: AttachmentPreparationSource
    ) {
        guard attachments.contains(where: { $0.id == attachmentID }) else { return }

        attachmentPreparationJobs[attachmentID]?.task?.cancel()
        updateAttachment(
            id: attachmentID,
            detail: "Preparing…",
            preparationState: .preparing
        )

        let attemptID = UUID()
        attachmentPreparationJobs[attachmentID] = AttachmentPreparationJob(
            source: source,
            attemptID: attemptID,
            task: nil
        )
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            switch source {
            case .photo(let item):
                await preparePhotoAttachment(attachmentID: attachmentID, attemptID: attemptID) {
                    guard item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }),
                          let stagedURL = try await item.loadTransferable(type: GhosttyPhotoPickerTransfer.self)?
                              .stagedURL else {
                        return nil
                    }
                    do {
                        return try await GhosttyAttachmentPhotoPreparation.preparePhoto(at: stagedURL)
                    } catch {
                        GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
                        throw error
                    }
                }
            case .video(let loadStagedFile):
                await prepareVideoAttachment(
                    attachmentID: attachmentID,
                    attemptID: attemptID,
                    loadStagedFile: loadStagedFile
                )
            case .capturedPhoto(let image):
                // The camera's JPEG is already made the way a picture is sent.
                await preparePhotoAttachment(attachmentID: attachmentID, attemptID: attemptID) {
                    try await Task.detached(priority: .userInitiated) {
                        let photo = try GhosttyAttachmentPhotoPreparation.preparedCapturedPhotoSynchronously(image)
                        let stagedURL = try GhosttyAttachmentStagingStore.stageDataSynchronously(
                            photo.jpegData,
                            filename: GhosttyAttachmentStagingStore.imageFilename(
                                title: "Photo",
                                contentTypes: [Self.capturedPhotoContentType]
                            )
                        )
                        return GhosttyAttachmentPhotoPreparation.PreparedPhoto(
                            url: stagedURL,
                            contentType: Self.capturedPhotoContentType,
                            previewData: photo.previewData
                        )
                    }.value
                }
            case .pictureFile(let file):
                guard let prepared = try? await GhosttyAttachmentPhotoPreparation.preparePictureFile(file) else {
                    failAttachmentPreparation(attachmentID, attemptID: attemptID)
                    return
                }
                let picture = GhosttyPendingAttachment.picture(fileURL: prepared.url, previewData: prepared.previewData)
                // Known from now on by the name it is sent under.
                applyPreparedAttachment(picture, to: attachmentID, attemptID: attemptID, title: picture.title)
            case .pastedFile(let url):
                await preparePastedFileAttachment(
                    url,
                    attachmentID: attachmentID,
                    attemptID: attemptID
                )
            case .pastedImage(let image):
                await preparePastedImageAttachment(
                    image,
                    attachmentID: attachmentID,
                    attemptID: attemptID
                )
            }
        }

        guard attachmentPreparationJobs[attachmentID]?.attemptID == attemptID else {
            task.cancel()
            return
        }
        attachmentPreparationJobs[attachmentID]?.task = task
    }

    /// Prepares a photo from the library or the camera. `preparePhoto` stages the picture and makes it the way it is
    /// sent, or returns nil when there is no picture; if it throws once something is staged, it removes that itself.
    private func preparePhotoAttachment(
        attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID,
        preparedWith preparePhoto: () async throws -> GhosttyAttachmentPhotoPreparation.PreparedPhoto?
    ) async {
        guard let title = attachments.first(where: { $0.id == attachmentID })?.title else {
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
            return
        }

        var stagedURL: URL?
        do {
            guard let prepared = try await preparePhoto() else {
                failAttachmentPreparation(attachmentID, attemptID: attemptID)
                return
            }
            stagedURL = prepared.url
            try Task.checkCancellation()

            // The photo keeps the title it has then: it is sent under its number as that is when it is sent.
            applyPreparedAttachment(
                .photo(title: title, fileURL: prepared.url, previewData: prepared.previewData),
                to: attachmentID,
                attemptID: attemptID
            )
        } catch is CancellationError {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
        } catch {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
        }
    }

    /// A video is staged as its original file and sent as it is. It keeps the title it has then, as a photo does.
    private func prepareVideoAttachment(
        attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID,
        loadStagedFile: @Sendable () async throws -> URL?
    ) async {
        guard let title = attachments.first(where: { $0.id == attachmentID })?.title else {
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
            return
        }
        var stagedURL: URL?
        do {
            guard let url = try await loadStagedFile() else {
                failAttachmentPreparation(attachmentID, attemptID: attemptID)
                return
            }
            stagedURL = url
            try Task.checkCancellation()
            // The still is made here, once, off the main thread; the chip shows the file tile without one.
            let poster = await Task.detached(priority: .userInitiated) {
                await GhosttyVideoPosterGenerator.posterIfPossible(for: url)
            }.value
            try Task.checkCancellation()
            applyPreparedAttachment(
                .video(title: title, fileURL: url, poster: poster),
                to: attachmentID,
                attemptID: attemptID
            )
        } catch is CancellationError {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
        } catch {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
        }
    }

    private func preparePastedFileAttachment(
        _ url: URL,
        attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID
    ) async {
        var stagedURL: URL?
        do {
            // A pasted file that holds a picture is a picture, as one picked in Files is.
            let prepared = try await Task.detached(priority: .userInitiated) { () throws -> GhosttyPendingAttachment in
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                guard GhosttyAttachmentPhotoPreparation.isPicture(at: url) else {
                    return .file(url: try GhosttyAttachmentStagingStore.stageFileURLSynchronously(url))
                }
                let picture = try GhosttyAttachmentPhotoPreparation.preparePictureFileSynchronously(
                    at: url,
                    filename: url.lastPathComponent
                )
                return .picture(fileURL: picture.url, previewData: picture.previewData)
            }.value
            if case .file(let url) = prepared.payload {
                stagedURL = url
            }
            try Task.checkCancellation()
            applyPreparedAttachment(
                prepared,
                to: attachmentID,
                attemptID: attemptID,
                title: prepared.kind == .picture ? prepared.title : nil
            )
        } catch is CancellationError {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
        } catch {
            if let stagedURL {
                GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            }
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
        }
    }

    private func preparePastedImageAttachment(
        _ image: GhosttyAttachmentPasteboardSnapshot.PastedImage,
        attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID
    ) async {
        guard let attachment = await GhosttyAttachmentPasteboardSnapshot.imageAttachment(from: image) else {
            failAttachmentPreparation(attachmentID, attemptID: attemptID)
            return
        }
        applyPreparedAttachment(attachment, to: attachmentID, attemptID: attemptID)
    }

    /// The attachment becomes what was prepared, a pasted file perhaps a picture, and keeps its title, which may have
    /// changed while it was prepared, unless `title` is given.
    private func applyPreparedAttachment(
        _ preparedAttachment: GhosttyPendingAttachment,
        to attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID,
        title: String? = nil
    ) {
        guard attachmentPreparationJobs[attachmentID]?.attemptID == attemptID,
              attachments.contains(where: { $0.id == attachmentID }) else {
            GhosttyAttachmentStagingStore.cleanup([preparedAttachment])
            return
        }

        guard let index = attachments.firstIndex(where: { $0.id == attachmentID }) else { return }
        attachments[index] = GhosttyPendingAttachment(
            id: attachmentID,
            kind: preparedAttachment.kind,
            title: title ?? attachments[index].title,
            detail: preparedAttachment.detail,
            payload: preparedAttachment.payload,
            previewPayload: preparedAttachment.previewPayload,
            preparationState: .ready,
            videoPoster: preparedAttachment.videoPoster
        )
        attachmentPreparationJobs.removeValue(forKey: attachmentID)
    }

    private func failAttachmentPreparation(
        _ attachmentID: GhosttyPendingAttachment.ID,
        attemptID: UUID,
        detail: String = "Couldn’t load"
    ) {
        guard attachmentPreparationJobs[attachmentID]?.attemptID == attemptID else { return }
        guard attachments.contains(where: { $0.id == attachmentID }) else {
            attachmentPreparationJobs.removeValue(forKey: attachmentID)
            return
        }

        updateAttachment(
            id: attachmentID,
            detail: detail,
            preparationState: .failed
        )
        attachmentPreparationJobs[attachmentID]?.task = nil
    }

    private func updateAttachment(
        id: UUID,
        payload: GhosttyAttachmentPayload? = nil,
        previewPayload: GhosttyAttachmentPreviewPayload? = nil,
        detail: String,
        preparationState: GhosttyPendingAttachment.PreparationState? = nil
    ) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        attachments[index] = attachments[index].updating(
            payload: payload,
            previewPayload: previewPayload,
            detail: detail,
            preparationState: preparationState
        )
    }

    private func attachmentPreparationMessage(
        for attachments: [GhosttyPendingAttachment]
    ) -> String {
        if attachments.contains(where: \.didFailPreparingTransferSource) {
            return "An attachment couldn’t load. Retry or remove it."
        }
        if attachments.contains(where: \.isPreparingTransferSource) {
            return "An attachment is still preparing."
        }
        return "An attachment isn’t ready yet."
    }

    private func attachmentSendFailureMessage(for error: Error) -> String {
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
}
