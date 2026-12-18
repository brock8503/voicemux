import SwiftUI
import UIKit

/// The drawer's text box: the terminal's compose bar with its text, dictation and send, without attachments.
/// It takes the keyboard whether or not a conversation is live; sending without one starts it. A hardware
/// keyboard's Return sends and Shift-Return starts a new line.
struct AgentComposerView: View {
    /// The draft, kept by the session so it outlasts the drawer's sheet.
    @Binding var text: String
    /// Whether it takes text and sends; the drawer's always does.
    var isEnabled = true
    /// Set to have the text box take the keyboard once it is enabled; cleared once it has.
    var focusRequest: Binding<Bool> = .constant(false)
    /// While the agent's voice conversation has the microphone.
    var isDictationBlocked = false
    /// Set while nothing can take a message: Send then leaves the draft alone and calls `onBlockedSend` with it.
    var onBlockedSend: ((String) -> Void)?
    /// The most height the composer may take, its padding included: the drawer's room under its top bar. Its text
    /// scrolls inside sooner rather than run the bar under the keyboard, keeping one line.
    var room: CGFloat?
    /// Called with the message and whether dictation wrote any of it.
    let onSend: (String, Bool) -> Void

    @StateObject private var composer = GhosttyComposerModel()
    @State private var responderHandoff = GhosttyKeyboardResponderHandoff()
    @State private var isFocused = false
    @State private var activationToken = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let placeholder = GhosttyComposeBar.placeholder

    /// Whether the drawer's composer is dictating, which a check-in waits out as it does the terminal's. Its model
    /// lives in this view, so the view keeps this up to date.
    private(set) static var isDictating = false

    /// Whether Send is on: with something to send, or while dictating, when Send waits for the words.
    static func canSend(draft: String, isEnabled: Bool, isDictating: Bool) -> Bool {
        isEnabled && (isDictating || message(draft) != nil)
    }

    /// The draft as it would be sent, or nil when there is nothing to send.
    static func message(_ draft: String) -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        GhosttyComposeBar(
            composer: composer,
            canSubmit: Self.canSend(
                draft: composer.draft, isEnabled: isEnabled, isDictating: composer.isDictating
            ),
            wantsKeyboardFocus: isFocused && isEnabled,
            isSoftwareKeyboardVisible: isFocused && isEnabled,
            isKeyboardDismissalActive: false,
            keyboardActivationToken: activationToken,
            keyboardResponderHandoff: responderHandoff,
            onKeyboardFocusRequest: { isFocused = true },
            // Asked before the field was in a window, the keyboard is taken once it is.
            onKeyboardResponderAttached: { if isFocused { activationToken &+= 1 } },
            onDismissKeyboard: { isFocused = false },
            onClose: { isFocused = false },
            onTakePhoto: nil,
            onChoosePhotos: {},
            onChooseFiles: {},
            onOpenAttachment: { _ in },
            onRetryAttachment: { _ in },
            onRemoveAttachment: { _ in },
            onPasteAttachment: { false },
            onStartDictation: composer.startDictation,
            onFinishDictation: composer.finishDictation,
            onSend: send,
            options: GhosttyComposeBarOptions(
                identifierPrefix: "agent.composer",
                placeholder: Self.placeholder,
                allowsAttachments: false,
                showsKeyboardDismissHandle: true,
                grabberClosesComposer: false,
                isInputEnabled: isEnabled,
                onHardwareReturn: send,
                tracksExternalTextInput: true,
                onEndEditing: { isFocused = false }
            )
        )
        // Re-read with the text size, as the field's font is.
        .environment(\.composerTextCap, Self.textCap(dynamicTypeSize))
        .environment(\.composerRoom, room.map {
            GhosttyComposerRoom(height: $0 - Self.verticalPadding, minimumText: Self.oneLine(dynamicTypeSize))
        })
        // Its own height whatever the drawer offers: giving way as the drawer resizes, it would trade height
        // with the transcript's lazy stack and never settle.
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.verticalPadding - Self.topPadding)
        .onAppear {
            composer.draft = text
            composer.isDictationBlocked = isDictationBlocked
            // New with each drawer, so the first tap on its mic would otherwise load the speech model.
            composer.dictationController.prepare(.drawerAppeared)
        }
        .onChange(of: text) { _, newValue in
            if composer.draft != newValue { composer.draft = newValue }
        }
        .onChange(of: composer.draft) { _, newValue in
            if text != newValue { text = newValue }
        }
        .onChange(of: isDictationBlocked) { _, blocked in
            composer.isDictationBlocked = blocked
            if blocked { composer.cancelDictation() }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                isFocused = false
                Self.conversationStopped(composer)
            }
        }
        .onChange(of: focusRequest.wrappedValue && isEnabled, initial: true) { _, requested in
            guard requested else { return }
            focusRequest.wrappedValue = false
            isFocused = true
            activationToken &+= 1
        }
        .onChange(of: scenePhase) { _, phase in Self.scenePhaseChanged(to: phase, composer) }
        .onReceive(composer.dictationController.$phase) { Self.dictationPhaseChanged($0) }
        .onDisappear {
            composer.stopDictationImmediately()
            // Its model goes with the drawer: no later phase would clear it.
            Self.dictationPhaseChanged(.idle)
            GhosttyMicrophoneEarly.shared.release("drawerClosed")
        }
        // The agent's sheet keeps the drawer's height while this has the keyboard.
        .preference(key: AgentComposerFocusKey.self, value: isFocused && isEnabled)
    }

    private func send() {
        if let onBlockedSend {
            onBlockedSend(composer.draft)
            return
        }
        let dictated = composer.usedDictation
        Self.send(from: composer, isEnabled: isEnabled) { message in
            text = ""
            onSend(message, dictated)
        }
    }

    /// How tall the text may grow before it scrolls: six lines at the default text size, fewer at the largest
    /// (`GhosttyComposerHeightLimit.drawerCap`). The field's text sits 5 points in from its top and bottom.
    static func textCap(_ size: DynamicTypeSize) -> CGFloat {
        GhosttyComposerHeightLimit.drawerCap(font: font(size), verticalInsets: textInsets)
    }

    /// One line of the field's text and the room above and below it: the least the room leaves it.
    static func oneLine(_ size: DynamicTypeSize) -> CGFloat {
        ceil(font(size).lineHeight + textInsets)
    }

    private static let topPadding: CGFloat = 8
    /// The padding above and below the bar.
    private static let verticalPadding: CGFloat = 18
    private static let textInsets: CGFloat = 10

    private static func font(_ size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return VoiceMuxFont.uiFont(.body, compatibleWith: traits, followsBoldText: false)
    }

    /// The conversation stopped while the user may be dictating: dictation stops, and what was heard stays in
    /// the draft, to send once a conversation is live again. A dictation still starting has heard nothing and ends.
    static func conversationStopped(_ composer: GhosttyComposerModel) {
        Task { await composer.finishDictation() }
    }

    /// The app went to the background (`phase`): dictation stops, keeping what was heard, as the terminal's does.
    /// The audio background mode keeps the app running, so it would go on recording, and with no conversation live
    /// the drawer stays up through it.
    static func scenePhaseChanged(to phase: ScenePhase, _ composer: GhosttyComposerModel) {
        guard phase == .background else { return }
        Task { await composer.finishDictation() }
    }

    /// Notes whether the drawer's composer is dictating (`isDictating`).
    static func dictationPhaseChanged(_ phase: GhosttyComposerDictationPhase) {
        isDictating = phase.isActive
    }

    /// Empties the draft and hands it to `deliver`. While dictation runs, that stops it and waits for the final
    /// transcript, so the words still being recognized go too. A draft of only whitespace isn't sent.
    static func send(from composer: GhosttyComposerModel, isEnabled: Bool, deliver: @escaping (String) -> Void) {
        guard isEnabled else { return }
        if composer.dictationController.phase.isActive {
            composer.dictationController.finish(afterTranscription: { [weak composer] in
                guard let composer else { return }
                send(from: composer, isEnabled: isEnabled, deliver: deliver)
            })
            return
        }
        guard let message = message(composer.draft) else { return }
        composer.draft = ""
        deliver(message)
    }
}

/// What a hardware key press does in the composer.
enum AgentComposerKey {
    enum Action: Equatable { case send, newline, textView }

    private static let modifiers: UIKeyModifierFlags = [.shift, .alternate, .command, .control]

    /// Return sends and Shift-Return starts a line. Any other key, Return with another modifier, and a Return
    /// that confirms marked text (an input method's composition) go to the text view.
    static func action(keyCode: UIKeyboardHIDUsage, modifiers flags: UIKeyModifierFlags, isComposing: Bool) -> Action {
        guard !isComposing, keyCode == .keyboardReturnOrEnter || keyCode == .keypadEnter else { return .textView }
        switch flags.intersection(modifiers) {
        case []: return .send
        case .shift: return .newline
        default: return .textView
        }
    }
}

