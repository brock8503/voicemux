import PhotosUI
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    /// The system keyboard's notifications, heard while this screen handles them.
    @ViewBuilder
    func observingKeyboard(_ content: some View) -> some View {
        content
            .modifier(ReleasesKeyboardForFeedbackReport(isPresented: $isFeedbackReportPresented, release: dismissComposerKeyboard))
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.willChangeFrame")
                updateKeyboardVisibility(with: $0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { notification in
                guard shouldHandleTerminalKeyboardNotification else { return }
#if DEBUG
                if VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TESTING"] == "1" {
                    uiTestKeyboardWillHideCount += 1
                }
#endif
                GhosttyRuntimeTrace.perf("kbd.willHide")
                updateKeyboardVisibility(with: notification)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.didShow")
                completeKeyboardDidShow()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                guard shouldHandleTerminalKeyboardNotification else { return }
                GhosttyRuntimeTrace.perf("kbd.didHide")
                completeKeyboardDidHide()
            }
    }

    /// External text input, the agent's drawer and the keyboard's owner, while this screen is in front.
    @ViewBuilder
    func observingInputOwners(_ content: some View) -> some View {
        content
            .onReceive(VoiceMuxExternalTextInput.shared.$isEditing) { editing in
                guard isSelected else { return }
                updateExternalTextInputEditing(editing)
            }
            .onChange(of: isSelected) { _, selected in
                updateExternalTextInputEditing(selected && VoiceMuxExternalTextInput.shared.isEditing)
            }
            .onReceive(agentDrawerPresentedPublisher) { presented in
                // SwiftUI subscribes again on each update and gets the current value, so only the drawer coming
                // up counts. Any keyboard of the screen's own (the terminal's or its compose bar's) would
                // lift the drawer over the terminal; taking it back docks the drawer.
                guard presented != isAgentDrawerPresented else { return }
                isAgentDrawerPresented = presented
                guard isSelected, presented else { return }
                if inputCoordinator.keyboardOwner != .none { inputCoordinator.dismissKeyboard() }
            }
            // The compose bar taking the keyboard docks the drawer, as the terminal taking it does.
            .onChange(of: inputCoordinator.keyboardOwner) { _, owner in
                guard isSelected, owner == .composer else { return }
                agentDrawerDocking?.dock()
            }
    }

    /// The shortcut and alias sheets, and the presentation log for each sheet the screen shows.
    @ViewBuilder
    func presentingSheets(_ content: some View) -> some View {
        content
            .logsPresentation("shortcuts-settings", isPresented: isShortcutsSettingsPresented)
            .logsPresentation("shortcut-editor", isPresented: shortcutEditorRequest != nil)
            .logsPresentation("attachment-preview", isPresented: attachmentPreviewRequest != nil)
            .logsPresentation("image-preview", isPresented: terminalImagePreview.image != nil)
            .logsPresentation("camera", isPresented: isAttachmentCameraPresented)
            .sheet(isPresented: $isShortcutsSettingsPresented) {
                ShortcutsSettingsSheet(store: shortcutStore, tmux: presentation.tmuxConfig)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .voicemuxSheetPresentationBackground()
                    .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
            .sheet(item: $aliasDetailRequest) { request in
                NavigationStack {
                    TmuxAliasDetailView(alias: request.alias)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { aliasDetailRequest = nil }
                                    .accessibilityIdentifier("tmuxAlias.done")
                            }
                        }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
            .sheet(item: $shortcutEditorRequest) { request in
                ShortcutEditorSheet(request: request) { shortcut, favorite in
                    shortcutStore.update {
                        $0.upsertShortcut(shortcut)
                        if favorite {
                            $0.setFavorite(true, shortcutID: shortcut.id)
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .voicemuxSheetPresentationBackground()
                .ghosttyTerminalChromePresentation(presentation.terminalTheme)
            }
    }

    /// The attachment and image previews, the binding's close dialog, and the camera, photos and file pickers.
    @ViewBuilder
    func presentingPickers(_ content: some View) -> some View {
        content
            .sheet(item: $attachmentPreviewRequest) { request in
                GhosttyAttachmentPreviewSheet(
                    attachments: composerAttachmentsBinding,
                    initiallySelectedAttachmentID: request.attachmentID,
                    theme: presentation.terminalTheme,
                    onRemove: removePendingAttachment
                )
            }
            .sheet(item: terminalImagePreviewBinding) { image in
                GhosttyTerminalImagePreview(image: image, theme: presentation.terminalTheme, location: navigationLocation)
            }
            .modifier(GhosttyBindingCloseDialog(request: $bindingCloseRequest, perform: performBindingClose))
            .fullScreenCover(isPresented: $isAttachmentCameraPresented) {
                GhosttyAttachmentCameraPicker(onFinish: handleAttachmentCameraCapture)
                    .ignoresSafeArea()
            }
            .photosPicker(
                isPresented: $isAttachmentPhotosPickerPresented,
                selection: $attachmentPhotoSelections,
                maxSelectionCount: Self.maxAttachmentPhotoSelectionCount,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos])
            )
            .fileImporter(
                isPresented: $isAttachmentFileImporterPresented,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true,
                onCompletion: handleAttachmentFileSelection
            )
    }
}
