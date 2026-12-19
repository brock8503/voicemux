import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ConnectionSetupView {
    func textInputRow(
        title: String,
        placeholder: String,
        keyPath: WritableKeyPath<TmuxConnectionDraft, String>,
        field: Field,
        validationMessage: String?,
        textInputAutocapitalization: TextInputAutocapitalization = .never,
        autocorrectionDisabled: Bool = true,
        keyboardType: UIKeyboardType = .default,
        submitLabel: SubmitLabel = .next,
        note: FieldNote? = nil
    ) -> some View {
        ConnectionTextInputRow(
            title: title,
            placeholder: placeholder,
            text: binding(for: keyPath),
            focus: $focusedField,
            field: field,
            validationMessage: validationMessage,
            textInputAutocapitalization: textInputAutocapitalization,
            autocorrectionDisabled: autocorrectionDisabled,
            keyboardType: keyboardType,
            submitLabel: submitLabel,
            note: note.map { ConnectionTextInputRow<Field>.Note(text: $0.text, detail: $0.detail) },
            accessibilityIdentifier: field.accessibilityIdentifier,
            onSubmit: { advance(from: field) }
        )
    }

    struct FieldNote {
        let text: String
        var detail: String?
    }

    /// Under a backend's path: what the server's last check found wrong there, or, on Automatic, where it
    /// found the program.
    private func executablePathNote(for backend: SessionBackend, path: String) -> FieldNote? {
        if let problem = backendProblems[backend] {
            return FieldNote(text: problem.pathNote(for: backend), detail: problem.detail)
        }
        guard path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let found = foundExecutables[backend]
        else {
            return nil
        }
        return FieldNote(text: "Using \(found)")
    }

    static let advancedPathRowID = "connection.advanced.path"

    /// A tap on a control rather than a field takes the keyboard down, so what it shows isn't under it.
    func releaseKeyboard() {
        focusedField = nil
        dismissKeyboard()
    }

    func tmuxExecutableInputRow() -> some View {
        textInputRow(
            title: "tmux Executable Path",
            placeholder: "Automatic",
            keyPath: \.tmuxExecutablePath,
            field: .tmuxExecutablePath,
            validationMessage: tmuxExecutablePathMessage,
            keyboardType: .URL,
            submitLabel: .go,
            note: executablePathNote(for: .tmux, path: draft.tmuxExecutablePath)
        )
    }

    func sessionNameInputRow(title: String) -> some View {
        textInputRow(
            title: title,
            placeholder: "e.g. main, work",
            keyPath: \.sessionName,
            field: .sessionName,
            validationMessage: sessionNameMessage,
            submitLabel: .go,
            note: sessionNameNote
        )
    }

    /// tmux keeps a name with '.' or ':' with '_' in their place, and that's the name VoiceMux saves.
    private var sessionNameNote: FieldNote? {
        let name = draft.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = TmuxSessionName.kept(name)
        return kept == name ? nil : FieldNote(text: "tmux will name it \(kept).")
    }

    func passwordInputRow(validationMessage: String?) -> some View {
        ConnectionTextInputRow(
            title: "Password",
            placeholder: isClosing ? "" : "Required",
            text: secureBinding(for: \.password),
            focus: $focusedField,
            field: .password,
            validationMessage: validationMessage,
            submitLabel: nextField(after: .password) == nil ? .go : .next,
            isSecure: true,
            accessibilityIdentifier: Field.password.accessibilityIdentifier,
            onSubmit: { advance(from: .password) }
        )
    }

    func tailscaleAuthenticationRow() -> some View {
        Text(
            "Signs in with your Tailscale identity, so you don’t need a password or key. " +
            "If Tailscale asks you to verify, VoiceMux offers to open the verification page."
        )
        .font(VoiceMuxFont.footnote)
        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        .padding(.vertical, 6)
        .accessibilityIdentifier("connection.authentication.tailscale-info")
    }

    @ViewBuilder
    func privateKeyInputRows() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let inspection = privateKeyInspection {
                privateKeySelectedRows(inspection)
            } else {
                privateKeyEmptyRows()
            }

            fieldValidationMessage(privateKeyImportError ?? validation.privateKey)
        }
        .padding(.vertical, 6)

        if shouldShowPrivateKeyPassphrase {
            privateKeyPassphraseRow()
        }
    }

    private func binding(for keyPath: WritableKeyPath<TmuxConnectionDraft, String>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { newValue in
                // A host never has a space, nor a port a letter: they don't go in.
                let kept = switch keyPath {
                case \.host: TmuxConnectionDraft.hostInput(newValue)
                case \.port: TmuxConnectionDraft.portInput(newValue)
                default: newValue
                }
                onChange { draft in
                    draft[keyPath: keyPath] = newValue
                }
                // A field shows what was typed until its text changes: what was typed goes in first, then a frame
                // later what is kept, so the field drops the space or the letter as well.
                if kept != newValue {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        onChange { draft in
                            draft[keyPath: keyPath] = kept
                        }
                    }
                }
            }
        )
    }

    func secureBinding(
        for keyPath: WritableKeyPath<TmuxConnectionDraft, String>
    ) -> Binding<String> {
        isClosing ? .constant("") : binding(for: keyPath)
    }

    /// Segmented at regular sizes; at accessibility sizes, where "Password", "Private Key" and "Tailscale SSH"
    /// clip to "Passw…", a menu.
    @ViewBuilder
    var authenticationMethodPicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VoiceMuxMenuPicker(
                title: "Method",
                selection: authenticationKindBinding,
                valueTitle: Self.authenticationMethodTitle(draft.authenticationKind)
            ) {
                authenticationMethodOptions
            }
            .tint(.secondary)
            .accessibilityIdentifier("connection.authentication.method")
        } else {
            Picker("Method", selection: authenticationKindBinding) {
                authenticationMethodOptions
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("connection.authentication.method")
        }
    }

    private var authenticationMethodOptions: some View {
        ForEach([SSHAuthenticationKind.password, .privateKey, .none], id: \.self) { kind in
            Text(Self.authenticationMethodTitle(kind)).tag(kind)
        }
    }

    private static func authenticationMethodTitle(_ kind: SSHAuthenticationKind) -> String {
        switch kind {
        case .password: "Password"
        case .privateKey: "Private Key"
        case .none: "Tailscale SSH"
        }
    }

    var usesTmuxConfigBinding: Binding<Bool> {
        Binding(
            get: { draft.usesTmuxConfig },
            set: { newValue in
                releaseKeyboard()
                onChange { draft in
                    draft.usesTmuxConfig = newValue
                }
            }
        )
    }

    /// The server's "Share debug info" switch, which test builds alone show (`DebugShare`).
    var debugShareSection: some View {
        Section {
            Toggle("Share debug info with this server", isOn: Binding(
                get: { draft.sharesDebugInfo },
                set: { newValue in
                    releaseKeyboard()
                    onChange { $0.sharesDebugInfo = newValue }
                }
            ))
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("server.sharesDebugInfo")
        } footer: {
            Text(
                "Sends this app's log and, when asked, a screenshot to this server for debugging. "
                    + "Only in test builds."
            )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .connectionSetupListRowSurface()
    }

    private var authenticationKindBinding: Binding<SSHAuthenticationKind> {
        Binding(
            get: { draft.authenticationKind },
            set: { newValue in
                privateKeyImportError = nil
                publicKeyCopyMessage = nil
                // A control, not a field: the keyboard goes, so what the method shows below isn't under it.
                releaseKeyboard()
                onChange { draft in
                    draft.authenticationKind = newValue
                }
            }
        )
    }

    var importedPrivateKeyTitle: String {
        if draft.secureEnclaveKey != nil {
            return "Secure Enclave key"
        }
        if !draft.privateKeyFileName.isEmpty {
            return draft.privateKeyFileName
        }
        return privateKeyInspection?.keyType.displayName ?? "Private key"
    }

    var importedPrivateKeySubtitle: String {
        if let inspection = privateKeyInspection {
            return "\(inspection.keyType.displayName) \(inspection.publicFingerprint)"
        }
        return "Private key"
    }

    private var privateKeyInspection: SSHPrivateKeyInspection? {
        try? draft.privateKeyCredential.inspect()
    }

    var shouldShowPrivateKeyPassphrase: Bool {
        guard draft.authenticationKind == .privateKey else {
            return false
        }
        return privateKeyInspection?.isEncrypted == true || !draft.privateKeyPassphrase.isEmpty
    }
}
