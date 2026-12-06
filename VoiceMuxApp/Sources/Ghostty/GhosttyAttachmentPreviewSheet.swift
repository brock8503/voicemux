import ImageIO
import SwiftUI
import UIKit

/// The attachments of a draft, one at a time, in the preview drawer: Share on the left, the one in view's name
/// over where it is among them and its size, and Done on the right. Swiping or tapping a page dot moves between
/// them; under the one in view, Markup (a picture) and Remove. Markup takes the drawer to full height.
struct GhosttyAttachmentPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedAttachmentID: UUID?
    @State private var markupRequest: GhosttyAttachmentMarkupRequest?
    @State private var markupFailureMessage: String?
    @State private var detent: PresentationDetent = .medium
    /// What the share sheet hands on, built when Share is tapped: a picture is decoded then, not on every redraw.
    @State private var sharing: SharedItems?

    private struct SharedItems: Identifiable {
        let id = UUID()
        let items: [Any]
    }
    @Binding var attachments: [GhosttyPendingAttachment]
    let theme: TerminalTheme
    let onRemove: (GhosttyPendingAttachment.ID) -> Void

    init(
        attachments: Binding<[GhosttyPendingAttachment]>,
        initiallySelectedAttachmentID: GhosttyPendingAttachment.ID,
        theme: TerminalTheme,
        onRemove: @escaping (GhosttyPendingAttachment.ID) -> Void
    ) {
        _attachments = attachments
        _selectedAttachmentID = State(initialValue: initiallySelectedAttachmentID)
        self.theme = theme
        self.onRemove = onRemove
    }

    var body: some View {
        Group {
            if let request = markupRequest {
                NavigationStack {
                    GhosttyAttachmentImageMarkupEditor(
                        imageURL: request.imageURL,
                        preview: request.preview,
                        onCancel: {
                            markupRequest = nil
                        },
                        onDone: { result in
                            saveMarkup(result, request: request)
                        }
                    )
                    .navigationBarTitleDisplayMode(.inline)
                    .containerBackground(.clear, for: .navigation)
                }
            } else {
                TerminalPreviewDrawer(
                    title: selectedAttachment?.title ?? "Attachment",
                    subtitle: selectedAttachment.map(subtitle(for:)),
                    titleIdentifier: "terminal.attachments.preview.title",
                    leading: {
                        if let selectedAttachment, Self.canShare(selectedAttachment) {
                            Button {
                                sharing = SharedItems(items: Self.shareItems(for: selectedAttachment))
                            } label: {
                                Image(systemName: "square.and.arrow.up").terminalPreviewDrawerButton()
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Share")
                            .accessibilityIdentifier("terminal.attachments.preview.share")
                        }
                    },
                    trailing: {
                        Button {
                            Haptic.tap()
                            dismiss()
                        } label: {
                            Image(systemName: "checkmark").terminalPreviewDrawerButton()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Done")
                        .accessibilityIdentifier("terminal.attachments.preview.close")
                    },
                    content: { previewStage }
                )
            }
        }
        .onAppear {
            ensureSelectedAttachment()
        }
        .onChange(of: attachments) { _, attachments in
            if attachments.isEmpty {
                dismiss()
            } else {
                ensureSelectedAttachment()
            }
        }
        // Markup needs the room.
        .onChange(of: markupRequest != nil) { _, isMarkingUp in
            if isMarkingUp { detent = .large }
        }
        .alert(
            "Markup Unavailable",
            isPresented: markupFailureAlertBinding,
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(markupFailureMessage ?? "Markup could not be opened.")
            }
        )
        .sheet(item: $sharing) { sharing in
            GhosttyTerminalImageShareSheet(items: sharing.items)
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .terminalPreviewDrawerPresentation(theme, detent: $detent)
    }

    /// The one in view, then the dots that move between them and what can be done to it.
    private var previewStage: some View {
        VStack(spacing: 10) {
            pager
            if attachments.count > 1 {
                pageDots
            }
            if let selectedAttachment {
                HStack(spacing: 10) {
                    if selectedAttachment.supportsImageMarkup {
                        markupButton(for: selectedAttachment)
                    }
                    removeButton(for: selectedAttachment)
                }
                .padding(.bottom, 14)
            }
        }
    }

    /// "Attachment 2 of 3 · 1.2 MB": where the one in view is among them, and its size when known.
    private func subtitle(for attachment: GhosttyPendingAttachment) -> String {
        Self.subtitle(
            position: (attachments.firstIndex { $0.id == attachment.id } ?? 0) + 1,
            count: attachments.count,
            byteCount: Self.byteCount(of: attachment)
        )
    }

    static func subtitle(position: Int, count: Int, byteCount: Int64?) -> String {
        let place = "Attachment \(position) of \(count)"
        guard let byteCount else { return place }
        return place + " \u{00B7} " + ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    static func byteCount(of attachment: GhosttyPendingAttachment) -> Int64? {
        switch attachment.previewPayload {
        case .imageData(let data): Int64(data.count)
        case .securityScopedFile(let file): file.fileSize
        case .file(let url): (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        case .link, .text, nil: nil
        }
    }

    /// Whether Share has anything to hand on, asked as the header draws: a picture's bytes are only checked to be a
    /// picture, which reads its header and decodes nothing.
    static func canShare(_ attachment: GhosttyPendingAttachment) -> Bool {
        switch attachment.previewPayload {
        case .imageData(let data):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
            return CGImageSourceGetType(source) != nil && CGImageSourceGetCount(source) > 0
        case .file, .link, .text:
            return true
        case .securityScopedFile, nil:
            return false
        }
    }

    /// What Share hands on: a picture as a picture (so Save Image is offered), a file or link as itself, text as
    /// text. A file kept only by a bookmark has nothing to hand on.
    static func shareItems(for attachment: GhosttyPendingAttachment) -> [Any] {
        switch attachment.previewPayload {
        case .imageData(let data): UIImage(data: data).map { [$0] } ?? []
        case .file(let url), .link(let url): [url]
        case .text(let text): [text]
        case .securityScopedFile, nil: []
        }
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(attachments) { attachment in
                let isInView = isSelected(attachment)
                Button {
                    guard !isInView else { return }
                    Haptic.selection()
                    withAnimation(.snappy) {
                        selectedAttachmentID = attachment.id
                    }
                } label: {
                    Circle()
                        .fill(isInView ? GhosttySheetPalette.primary : GhosttySheetPalette.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(attachment.title)
                .accessibilityAddTraits(isInView ? .isSelected : [])
                .accessibilityIdentifier("terminal.attachments.preview.thumbnail")
            }
        }
        .accessibilityIdentifier("terminal.attachments.preview.strip")
    }

    /// Opens on the selected attachment, also when it comes back after markup: a paging scroll view bound to the
    /// selection opened on the first one instead, while the toolbar acted on the selected one.
    private var pager: some View {
        TabView(selection: $selectedAttachmentID) {
            ForEach(attachments) { attachment in
                page(attachment)
                    .tag(Optional(attachment.id))
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .accessibilityIdentifier("terminal.attachments.preview.pager")
    }

    private func markupButton(for attachment: GhosttyPendingAttachment) -> some View {
        Button {
            Haptic.chromeControlPress()
            beginMarkup(attachment)
        } label: {
            Label("Markup", systemImage: "pencil.tip.crop.circle")
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("terminal.attachments.preview.markup-selected")
    }

    private func removeButton(for attachment: GhosttyPendingAttachment) -> some View {
        Button(role: .destructive) {
            remove(attachment)
        } label: {
            Label("Remove", systemImage: "trash")
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Color.red.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(attachment.title)")
        .accessibilityIdentifier("terminal.attachments.preview.remove")
    }

    private func remove(_ attachment: GhosttyPendingAttachment) {
        guard let index = attachments.firstIndex(where: { $0.id == attachment.id }) else { return }
        Haptic.chromeControlPress()
        let neighbor = attachments.indices.contains(index + 1)
            ? attachments[index + 1].id
            : (index > 0 ? attachments[index - 1].id : nil)
        withAnimation(.snappy) {
            selectedAttachmentID = neighbor
            onRemove(attachment.id)
        }
    }

    @ViewBuilder
    private func page(_ attachment: GhosttyPendingAttachment) -> some View {
        switch attachment.previewPayload {
        case .imageData(let data):
            imagePreview(data, isInView: isSelected(attachment))
        case .file(let url):
            filePreview(url)
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        case .securityScopedFile(let file):
            filePreview(file)
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        case .link(let url):
            linkPreview(url)
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        case .text:
            textPreview(textBinding: textBinding(for: attachment))
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        default:
            unavailablePreview
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        }
    }

    @ViewBuilder
    private func imagePreview(_ data: Data, isInView: Bool) -> some View {
        if Self.isPicture(data) {
            GhosttyAttachmentInteractiveImagePreview(imageData: data, isInView: isInView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            unavailablePreview
                .padding(GhosttyAttachmentPreviewStyle.pagePadding)
        }
    }

    /// Whether `data` holds a picture, from its header alone: the picture itself is decoded once, by the page.
    private static func isPicture(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    private func filePreview(_ url: URL) -> some View {
        GhosttyQuickLookPreview(url: url)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ghosttyAttachmentPreviewContentSurface()
            .accessibilityIdentifier("terminal.attachments.file-preview")
    }

    private func filePreview(_ file: GhosttySecurityScopedAttachmentFile) -> some View {
        GhosttyQuickLookPreview(file: file)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ghosttyAttachmentPreviewContentSurface()
            .accessibilityIdentifier("terminal.attachments.file-preview")
    }

    private func linkPreview(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "globe")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(VoiceMuxAccent.fill)
                        .accessibilityHidden(true)

                    Text(linkTitle(for: url))
                        .font(VoiceMuxFont.fixed(16, weight: .semibold))
                        .foregroundStyle(GhosttySheetPalette.primary)
                        .lineLimit(1)
                }

                Text(url.absoluteString)
                    .font(VoiceMuxFont.fixed(13, weight: .medium))
                    .foregroundStyle(GhosttySheetPalette.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            Spacer(minLength: 0)

            Link(destination: url) {
                Label("Open Link", systemImage: "arrow.up.forward")
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .background(VoiceMuxAccent.selectedFill, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(VoiceMuxAccent.fill.opacity(0.18), lineWidth: 0.75)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(GhosttyAttachmentPreviewStyle.contentPadding)
        .ghosttyAttachmentPreviewContentSurface()
        .accessibilityIdentifier("terminal.attachments.link-preview")
    }

    private func linkTitle(for url: URL) -> String {
        guard let host = url.host(percentEncoded: false), !host.isEmpty else {
            return "Link"
        }

        return host
    }

    @ViewBuilder
    private func textPreview(textBinding: Binding<String>) -> some View {
        TextEditor(text: textBinding)
            .font(VoiceMuxFont.font(.subheadline))
            .foregroundStyle(GhosttySheetPalette.primary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .tint(VoiceMuxAccent.fill)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(GhosttyAttachmentPreviewStyle.contentPadding)
            .ghosttyAttachmentPreviewContentSurface()
            .accessibilityIdentifier("terminal.attachments.text-editor")
    }

    private var unavailablePreview: some View {
        VStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(GhosttySheetPalette.secondary)

            Text("Preview unavailable")
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(GhosttySheetPalette.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(GhosttyAttachmentPreviewStyle.contentPadding)
        .ghosttyAttachmentPreviewContentSurface()
    }

    private var selectedAttachment: GhosttyPendingAttachment? {
        if let selectedAttachmentID,
           let attachment = attachments.first(where: { $0.id == selectedAttachmentID }) {
            return attachment
        }

        return attachments.first(where: \.isPreviewable) ?? attachments.first
    }

    private func isSelected(_ attachment: GhosttyPendingAttachment) -> Bool {
        selectedAttachment?.id == attachment.id
    }

    private func ensureSelectedAttachment() {
        guard !attachments.isEmpty else {
            selectedAttachmentID = nil
            return
        }

        if let selectedAttachmentID,
           attachments.contains(where: { $0.id == selectedAttachmentID }) {
            return
        }

        selectedAttachmentID = (attachments.first(where: \.isPreviewable) ?? attachments[0]).id
    }

    private func textBinding(for attachment: GhosttyPendingAttachment) -> Binding<String> {
        Binding {
            guard let currentAttachment = attachments.first(where: { $0.id == attachment.id }),
                  case .text(let text) = currentAttachment.payload else {
                return ""
            }

            return text
        } set: { text in
            updateTextAttachment(id: attachment.id, text: text)
        }
    }

    private func updateTextAttachment(id: UUID, text: String) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }

        attachments[index] = attachments[index].updatingText(text)
    }

    private var markupFailureAlertBinding: Binding<Bool> {
        Binding {
            markupFailureMessage != nil
        } set: { isPresented in
            if !isPresented {
                markupFailureMessage = nil
            }
        }
    }

    /// The editor opens at once on the attachment's own file and reads the picture itself.
    private func beginMarkup(_ attachment: GhosttyPendingAttachment) {
        guard markupRequest == nil,
              attachment.supportsImageMarkup,
              let filename = attachment.imageMarkupFilename,
              case .file(let imageURL) = attachment.payload else {
            return
        }

        var preview: UIImage?
        if case .imageData(let data) = attachment.previewPayload {
            preview = UIImage(data: data)
        }
        markupFailureMessage = nil
        markupRequest = GhosttyAttachmentMarkupRequest(
            attachmentID: attachment.id,
            imageURL: imageURL,
            preview: preview,
            sourceFilename: filename
        )
    }

    private func saveMarkup(
        _ result: GhosttyAttachmentImageMarkupResult,
        request: GhosttyAttachmentMarkupRequest
    ) {
        Task {
            do {
                let saveStartedAt = GhosttyRuntimeTrace.nowNanos()
                let stagedURL = try await stageMarkupData(
                    result.picture.data,
                    filename: GhosttyAttachmentImageMarkupRenderer.outputFilename(
                        for: request.sourceFilename,
                        contentType: result.picture.contentType
                    )
                )

                let applyStartedAt = GhosttyRuntimeTrace.nowNanos()
                applyMarkup(
                    request: request,
                    stagedURL: stagedURL,
                    previewData: result.previewData
                )
                let completedAt = GhosttyRuntimeTrace.nowNanos()
                GhosttyRuntimeTrace.perf(
                    "attachment.markup.save format=\(result.picture.contentType.preferredFilenameExtension ?? "?") bytes=\(result.picture.data.count) save_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: saveStartedAt, to: completedAt)) apply_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: applyStartedAt, to: completedAt)) done_total_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: result.renderStartedAt, to: completedAt)) post_render_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: result.renderCompletedAt, to: completedAt))"
                )
            } catch {
                markupRequest = nil
                markupFailureMessage = "Markup could not be saved."
            }
        }
    }

    private func stageMarkupData(_ data: Data, filename: String) async throws -> URL {
        let startedAt = GhosttyRuntimeTrace.nowNanos()
        let url = try await GhosttyAttachmentStagingStore.stageData(data, filename: filename)
        GhosttyRuntimeTrace.perf(
            "attachment.markup.stage bytes=\(data.count) elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: startedAt))"
        )
        return url
    }

    private func applyMarkup(
        request: GhosttyAttachmentMarkupRequest,
        stagedURL: URL,
        previewData: Data
    ) {
        defer {
            markupRequest = nil
        }

        guard let index = attachments.firstIndex(where: { $0.id == request.attachmentID }) else {
            GhosttyAttachmentStagingStore.cleanupSynchronously([stagedURL])
            return
        }

        let previousAttachment = attachments[index]
        attachments[index] = previousAttachment.updatingAnnotatedImage(
            fileURL: stagedURL,
            previewData: previewData
        )
        GhosttyAttachmentStagingStore.cleanup([previousAttachment])
    }

}

private struct GhosttyAttachmentMarkupRequest {
    let attachmentID: UUID
    let imageURL: URL
    let preview: UIImage?
    let sourceFilename: String
}
