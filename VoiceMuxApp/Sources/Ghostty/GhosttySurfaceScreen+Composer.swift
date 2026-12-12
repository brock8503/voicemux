import Combine
import SwiftUI
import UIKit

extension GhosttySurfaceScreen {
    var composerUpdates: AnyPublisher<Void, Never> {
        guard isSelected else {
            return Empty(completeImmediately: false).eraseToAnyPublisher()
        }
        // Draft keystrokes and dictation updates re-render only the compose
        // bar, which observes the composer directly. The screen re-evaluates
        // solely for composer state its own chrome and sheets render. Each
        // branch drops the value replayed on (re)subscription so body
        // evaluations don't feed back into new invalidations.
        let presented = composer.$isPresented
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        let submitting = composer.$isSubmitting
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        let attachments = composer.$attachments
            .removeDuplicates().dropFirst()
            .map { _ in () }.eraseToAnyPublisher()
        return Publishers.MergeMany([presented, submitting, attachments])
            .eraseToAnyPublisher()
    }

    var isActiveComposerPresented: Bool {
        isSelected && composer.isPresented
    }

    var isComposerChromeHeightTransient: Bool {
        isActiveComposerPresented && composer.dictationController.phase.isActive
    }

    var composerAttachmentsBinding: Binding<[GhosttyPendingAttachment]> {
        Binding(
            get: { composer.attachments },
            set: { composer.attachments = $0 }
        )
    }

#if DEBUG
    /// VOICEMUX_UI_TEST_COMPOSER_VIDEO=1: the first time the composer opens, a test movie joins it as a video picked
    /// in the library does, since UI tests can't reach the photo library.
    func attachUITestVideoOnceTheComposerOpens() async {
        guard VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_COMPOSER_VIDEO"] == "1" else { return }
        while !composer.isPresented {
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
        }
        composer.addPickedMedia(
            [
                .video(contentTypes: [.quickTimeMovie]) {
                    let movie = FileManager.default.temporaryDirectory.appendingPathComponent("UITestVideo.mov")
                    try await GhosttyDebugTestMovie.write(to: movie)
                    return try await GhosttyAttachmentStagingStore.stageFileURL(movie)
                },
            ],
            preparing: attachmentTransferServiceFactory()
        )
    }
#endif

    @ViewBuilder
    func selectedComposerBar() -> some View {
        if isSelected {
            GhosttyComposeBar(
                composer: composer,
                canSubmit: isTerminalConnectedForInput,
                wantsKeyboardFocus: GhosttyComposerResponderFocusPolicy(
                    keyboardMode: inputCoordinator.keyboardMode,
                    keyboardOwner: inputCoordinator.keyboardOwner,
                    isTransientInputOwnerPresented: isTransientInputOwnerPresented
                ).wantsFirstResponder,
                isSoftwareKeyboardVisible: inputCoordinator.keyboardMode == .system
                    && inputCoordinator.keyboardOwner == .composer
                    && softwareKeyboardOverlapHeight > 0,
                isKeyboardDismissalActive: terminalViewportCoordinator.isKeyboardTransitionActive
                    && terminalViewportCoordinator.keyboardTransitionTarget == .hidden,
                keyboardActivationToken: inputCoordinator.composerActivationToken,
                keyboardResponderHandoff: keyboardResponderHandoff,
                onKeyboardFocusRequest: handleComposerKeyboardFocusRequest,
                onKeyboardResponderAttached: handleComposerKeyboardResponderAttached,
                onDismissKeyboard: dismissComposerKeyboard,
                onClose: closeComposer,
                onTakePhoto: attachmentCameraAction,
                onChoosePhotos: openAttachmentPhotosPicker,
                onChooseFiles: openAttachmentFilePicker,
                onOpenAttachment: showPendingAttachmentPreview,
                onRetryAttachment: retryPendingAttachment,
                onRemoveAttachment: removePendingAttachment,
                onPasteAttachment: handleComposerAttachmentPaste,
                onStartDictation: startComposerDictation,
                onCancelDictation: cancelComposerDictation,
                onFinishDictation: finishComposerDictation,
                onSend: submitComposer,
                options: terminalComposeBarOptions
            )
        }
    }

    /// The terminal's compose bar, with the composer row for the focused pane's app.
    private var terminalComposeBarOptions: GhosttyComposeBarOptions {
        var options = GhosttyComposeBarOptions.terminal
        options.rowItems = shownItems(presentation.composerItems)
        options.onRunRowItem = { item in runInputSurfaceItem(item) }
        options.shellHistory = shellHistory.map { source in (source, { pickShellHistoryCommand($0, source: source) }) }
        return options
    }

    func openComposer() {
        guard !composer.isSubmitting else { return }
        withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
            composer.open()
        }
    }

    private func closeComposer() {
        if inputCoordinator.keyboardMode == .system,
           inputCoordinator.keyboardOwner == .composer {
            if isTerminalInputAvailable,
               keyboardResponderHandoff.transfer(to: .terminal) {
                inputCoordinator.transferKeyboardOwnerIfActive(
                    to: .terminal,
                    isOwnerAvailable: true
                )
            } else {
                GhosttyRuntimeTrace.perf(
                    "composer.toggle close fallback=dismissKeyboard terminalResponderUnavailable"
                )
                dismissComposerKeyboard()
            }
        }

        withAnimation(GhosttyKeyboardChromeAnimation.composerTransition) {
            composer.close()
        }
        GhosttyMicrophoneEarly.shared.release("composerClosed")
    }

    private func handleComposerKeyboardResponderAttached() {
        guard isActiveComposerPresented,
              inputCoordinator.keyboardMode == .system,
              inputCoordinator.keyboardOwner == .terminal else { return }
        guard keyboardResponderHandoff.transfer(to: .composer) else {
            GhosttyRuntimeTrace.perf(
                "composer.toggle open handoff deferred composerResponderUnavailable"
            )
            return
        }
        if inputCoordinator.keyboardOwner != .composer {
            inputCoordinator.transferKeyboardOwnerIfActive(
                to: .composer,
                isOwnerAvailable: true
            )
        }
    }

    private func startComposerDictation() {
        composer.startDictation()
    }

    private func cancelComposerDictation() {
        composer.cancelDictation()
    }

    private func finishComposerDictation() {
        composer.finishDictation()
    }

    private func handleComposerKeyboardFocusRequest() {
        guard isActiveComposerPresented else { return }
        guard inputCoordinator.keyboardMode != .system
                || inputCoordinator.keyboardOwner != .composer else { return }
        showComposerKeyboard()
    }

    func dismissComposerKeyboard() {
        guard isActiveComposerPresented,
              inputCoordinator.keyboardMode == .system,
              inputCoordinator.keyboardOwner == .composer else { return }

        let projection = GhosttyKeyboardToggleProjection(
            keyboardMode: inputCoordinator.keyboardMode,
            isInputAvailable: true
        )
        performKeyboardChromeStateChange {
            keyboardViewportTransitionCoordinator.performKeyboardToggleTransition(
                projection: projection,
                beginTransition: { request in
                    _ = beginKeyboardViewportTransition(request)
                },
                applyKeyboardToggle: {
                    inputCoordinator.dismissKeyboard()
                    return inputCoordinator.keyboardMode
                },
                completeTransition: completeKeyboardViewportTransition
            )
        }
    }

    private func showComposerKeyboard() {
        performKeyboardChromeStateChange {
            if inputCoordinator.keyboardMode == .hidden {
                let projection = GhosttyKeyboardToggleProjection(
                    keyboardMode: inputCoordinator.keyboardMode,
                    isInputAvailable: true
                )
                if let request = keyboardViewportTransitionCoordinator.transitionRequest(
                    forToggle: projection
                ) {
                    _ = beginKeyboardViewportTransition(request)
                }
            }
            inputCoordinator.showSystemKeyboard(
                owner: .composer,
                isOwnerAvailable: true
            )
        }
    }

    /// The message goes where it was written, captured now: the selected pane.
    private func submitComposer() {
        let interaction = model.terminalInteractionProjection
        guard isTerminalConnectedForInput,
              let surfaceID = interaction.selectedActiveLeafID else {
            composer.statusMessage = "Couldn’t send. Message kept."
            return
        }

        attachmentPreviewRequest = nil
        attachmentNotice = nil
        let selectedWindowName = model.windowSelectionSheetRenderProjection()
            .windows.first(where: \.isSelected)?.displayName
        composer.submit(
            to: GhosttyComposerSubmissionDestination(
                workspaceID: presentation.workspaceID,
                surfaceID: surfaceID,
                destinationLabel: GhosttyComposerSubmissionDestination.label(
                    sessionName: presentation.sessionName,
                    windowName: selectedWindowName
                ),
                makeAttachmentTransferService: attachmentTransferServiceFactory,
                prepareTerminalInput: {
                    terminalInputController.clearModifiers()
                    scrollComposerDestinationToBottom(surfaceID)
                },
                sendPaste: { text in
                    await sendTerminalPaste(text, to: surfaceID)
                },
                sendEnter: {
                    await sendComposerEnter(to: surfaceID)
                },
                historyPath: [navigationLocation.session, navigationLocation.window, navigationLocation.pane]
                    .compactMap { $0 }
            )
        )
    }

    func sendTerminalPaste(_ text: String, to surfaceID: UUID) async -> Bool {
        let action = terminalInputController.receivePaste(text)
        if let pendingPrefixInput = action.pendingPrefixInput {
            _ = submitTerminalText(pendingPrefixInput)
        }
        return await model.sendPasteAwaitingCommandCompletion(
            action.text,
            to: surfaceID
        )
    }

    private func sendComposerEnter(to surfaceID: UUID) async -> Bool {
        let keyCode = GhosttySurfaceKeyEvent.KeyCode.enter
        let start = GhosttyRuntimeTrace.nowNanos()
        let pressDelivered = await model.sendKeyEventAwaitingCommandCompletion(
            GhosttySurfaceKeyEvent(action: .press, keyCode: keyCode),
            to: surfaceID
        )
        guard pressDelivered else {
            GhosttyRuntimeTrace.perf(
                "composer.sendEnter delivered=false elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
            )
            return false
        }

        _ = model.sendKeyEvent(
            GhosttySurfaceKeyEvent(action: .release, keyCode: keyCode),
            to: surfaceID
        )
        GhosttyRuntimeTrace.perf(
            "composer.sendEnter delivered=true elapsed_ms=\(GhosttyRuntimeTrace.elapsedMilliseconds(from: start))"
        )
        return true
    }

    private func scrollComposerDestinationToBottom(_ surfaceID: UUID) {
        model.terminalManagedSurfaceLookup.managedSurface(for: surfaceID)?.scrollViewportToBottom()
    }
}
