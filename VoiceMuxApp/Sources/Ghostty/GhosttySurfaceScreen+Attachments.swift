import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    struct AttachmentPreviewRequest: Identifiable {
        let attachmentID: GhosttyPendingAttachment.ID

        var id: GhosttyPendingAttachment.ID {
            attachmentID
        }
    }

    private var pendingAttachmentInteractionProjection: GhosttyPendingAttachmentInteractionProjection {
        GhosttyPendingAttachmentInteractionProjection(
            hasPreviewableAttachments: composer.attachments.contains(where: \.isPreviewable),
            isTransferInProgress: composer.isSubmitting
        )
    }

    @ViewBuilder
    func attachmentNoticeLayer() -> some View {
        if let attachmentNotice {
            GhosttyAttachmentNoticeBanner(notice: attachmentNotice)
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(3)
        }
    }

    func removePendingAttachment(_ id: GhosttyPendingAttachment.ID) {
        withAnimation(.easeOut(duration: 0.14)) {
            composer.removeAttachment(id)
        }
    }

    func showPendingAttachmentPreview(_ attachmentID: GhosttyPendingAttachment.ID) {
        guard pendingAttachmentInteractionProjection.canOpenPreview,
              composer.attachments.contains(where: {
                  $0.id == attachmentID && $0.isPreviewable
              }) else {
            return
        }

        presentAfterDockingAgent {
            attachmentPreviewRequest = AttachmentPreviewRequest(attachmentID: attachmentID)
        }
    }

    func retryPendingAttachment(_ attachmentID: GhosttyPendingAttachment.ID) {
        composer.retryAttachment(attachmentID)
    }

    var attachmentCameraAction: (() -> Void)? {
        guard GhosttyAttachmentCameraPicker.isCameraAvailable else { return nil }
        return openAttachmentCamera
    }

    private func openAttachmentCamera() {
        Task { @MainActor in
            // Asked here so a refusal gets an explanation; the camera would otherwise open on a black screen.
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                presentAttachmentNotice("Camera access is off. Turn it on in Settings.")
                return
            }
            presentAfterDockingAgent { isAttachmentCameraPresented = true }
        }
    }

    func handleAttachmentCameraCapture(_ image: UIImage?) {
        isAttachmentCameraPresented = false
        guard let image else { return }

        withAnimation(.easeOut(duration: 0.16)) {
            composer.addCapturedPhoto(image, preparing: attachmentTransferServiceFactory())
            attachmentNotice = nil
        }
    }

    func openAttachmentPhotosPicker() {
        presentAfterDockingAgent { isAttachmentPhotosPickerPresented = true }
    }

    func openAttachmentFilePicker() {
        presentAfterDockingAgent { isAttachmentFileImporterPresented = true }
    }

    func handleAttachmentPhotoSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else {
            presentAttachmentNotice("Couldn’t add the photos.")
            return
        }

        withAnimation(.easeOut(duration: 0.16)) {
            guard composer.addPhotoSelections(items, preparing: attachmentTransferServiceFactory()) else {
                presentAttachmentNotice("Couldn’t add the photos.")
                return
            }
            attachmentNotice = nil
        }
    }

    func handleAttachmentFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else {
                presentAttachmentNotice("Couldn’t add the file.")
                return
            }

            Task {
                do {
                    let didAdd = try await composer.addSecurityScopedFiles(
                        urls,
                        preparing: attachmentTransferServiceFactory()
                    )
                    await MainActor.run {
                        guard didAdd else {
                            presentAttachmentNotice("Couldn’t add the file.")
                            return
                        }

                        withAnimation(.easeOut(duration: 0.16)) {
                            attachmentNotice = nil
                        }
                    }
                } catch {
                    await MainActor.run {
                        presentAttachmentNotice("Couldn’t add the file.")
                    }
                }
            }
        case .failure(let error):
            let nsError = error as NSError
            guard !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) else {
                return
            }
            presentAttachmentNotice("Couldn’t add the file.")
        }
    }

    func handleComposerAttachmentPaste() -> Bool {
        let pasteboard = UIPasteboard.general

        if pasteboard.hasImages {
            guard let image = GhosttyAttachmentPasteboardSnapshot.currentImage(pasteboard) else {
                presentAttachmentNotice("Couldn’t paste the image.")
                return false
            }
            withAnimation(.easeOut(duration: 0.16)) {
                composer.addPastedImage(image, preparing: attachmentTransferServiceFactory())
                attachmentNotice = nil
            }
            return true
        }

        if let url = pasteboard.url, url.isFileURL {
            stagePastedFile(url)
            return true
        }

        return false
    }

    private func stagePastedFile(_ url: URL) {
        withAnimation(.easeOut(duration: 0.16)) {
            composer.addPastedFile(url, preparing: attachmentTransferServiceFactory())
            attachmentNotice = nil
        }
    }

    private func presentAttachmentNotice(_ message: String) {
        let notice = GhosttyAttachmentNotice(message: message)
        withAnimation(.easeOut(duration: 0.16)) {
            attachmentNotice = notice
        }

        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }

            guard attachmentNotice?.id == notice.id else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                attachmentNotice = nil
            }
        }
    }
}
