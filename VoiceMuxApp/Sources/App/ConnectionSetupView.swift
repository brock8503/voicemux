import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct SSHPublicKeyInstallRequest: Identifiable {
    let id = UUID()
    let draft: TmuxConnectionDraft
    let target: SSHPublicKeyInstallTarget
    let setupSessionID: UUID
}

/// What a private key action row shows once its action has run.
private typealias PrivateKeyActionOutcome = ConnectionActionOutcome

struct ConnectionSetupView: View {
    let draft: TmuxConnectionDraft
    let validation: TmuxConnectionDraftValidation
    let mode: VoiceMuxRootModel.SetupMode
    let setupSessionID: UUID?
    let isActionInProgress: Bool
    let showsServerSummaryForNewSession: Bool
    /// What the server's last check found wrong with each backend whose executable the draft still names as
    /// checked: each path says it, and New Session says it for the kind chosen.
    let backendProblems: [SessionBackend: BackendProblem]
    /// Where the server's last check found each backend's program, for the backends the draft still names as
    /// checked: a path left on Automatic says it.
    let foundExecutables: [SessionBackend: String]
    /// Advanced starts open, on the paths, when the server page shows a backend's problem. A backend missing
    /// from a server where none of its sessions is saved leaves it closed.
    let opensAdvanced: Bool
    /// The sheet is closing, so the secure fields show empty. iOS offers to
    /// save the password in a secure field that is still filled when its
    /// sheet closes, and VoiceMux keeps server secrets in its own Keychain only.
    let isClosing: Bool
    let onChange: ((inout TmuxConnectionDraft) -> Void) -> Void
    let onConnect: () -> Void
    let publicKeyInstallTarget: (
        TmuxConnectionDraft
    ) throws -> SSHPublicKeyInstallTarget
    let preflightPublicKeyInstallation: @MainActor (
        TmuxConnectionDraft
    ) async throws -> SSHPublicKeyPreflightOutcome
    let appendPublicKey: @MainActor (TmuxConnectionDraft, String) async throws -> Void
    let verifyPublicKeyInstallation: @MainActor (TmuxConnectionDraft) async throws -> Void
    let trustSetupHostKey: @MainActor (SSHHostKeyTrustChallenge) throws -> Void

    enum Field: Hashable {
        case displayName
        case host
        case port
        case username
        case tmuxExecutablePath
        case password
        case privateKeyPassphrase
        case sessionName
    }

    @State private var privateKeyImportError: String?
    @State private var publicKeyCopyMessage: String?
    @State private var publicKeyInstallRequest: SSHPublicKeyInstallRequest?
    @State private var publicKeyInstallConfirmation: SSHPublicKeyInstallConfirmation?
    @State private var isAdvancedExpanded = false
    @FocusState private var focusedField: Field?
    @State private var hasFocusedOnOpen = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollViewReader { proxy in
            Form(content: {
                if showsEditableServerFields {
                    Section {
                        textInputRow(
                            title: "Name",
                            placeholder: "Required",
                            keyPath: \.displayName,
                            field: .displayName,
                            validationMessage: validation.displayName,
                            textInputAutocapitalization: .never,
                            autocorrectionDisabled: false,
                            accessibilityIdentifier: "connection.name"
                        )

                        textInputRow(
                            title: "IP or Hostname",
                            placeholder: "Required",
                            keyPath: \.host,
                            field: .host,
                            validationMessage: validation.host,
                            keyboardType: .URL,
                            accessibilityIdentifier: "connection.host"
                        )

                        textInputRow(
                            title: "Port",
                            placeholder: "22",
                            keyPath: \.port,
                            field: .port,
                            validationMessage: validation.port,
                            keyboardType: .numbersAndPunctuation,
                            accessibilityIdentifier: "connection.port"
                        )

                        textInputRow(
                            title: "User",
                            placeholder: "Required",
                            keyPath: \.username,
                            field: .username,
                            validationMessage: validation.username,
                            submitLabel: nextField(after: .username) == nil ? .go : .next,
                            accessibilityIdentifier: "connection.username"
                        )

                    } header: {
                        VoiceMuxSectionHeader("Server")
                    } footer: {
                        if let serverSectionFooter {
                            Text(serverSectionFooter)
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                                .accessibilityIdentifier("connection.server.footer")
                        }
                    }
                    .connectionSetupListRowSurface()
                }

                if showsServerSummary {
                    Section(voiceMuxHeader: "Server") {
                        ConnectionServerSummaryRow(draft: draft)
                    }
                    .connectionSetupListRowSurface()
                }

                if showsAuthenticationFields {
                    Section {
                        authenticationMethodPicker

                        switch draft.authenticationKind {
                        case .password:
                            passwordInputRow(validationMessage: validation.password)
                        case .privateKey:
                            privateKeyInputRows()
                        case .none:
                            tailscaleAuthenticationRow()
                        }
                    } header: {
                        VoiceMuxSectionHeader("Authentication")
                    }
                    .connectionSetupListRowSurface()
                }

                if showsEditableServerFields {
                    Section {
                        Toggle("Use this server's tmux config", isOn: usesTmuxConfigBinding)
                            .tint(VoiceMuxAccent.fill)
                            .accessibilityIdentifier("server.usesTmuxConfig")
                    } footer: {
                        Text(
                            "Theme, font and other settings from the server's @voicemux tmux options. "
                                + "What you change in Settings on this iPhone still wins."
                        )
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .connectionSetupListRowSurface()

                    Section {
                        advancedToggleRow
                        if isAdvancedShown {
                            tmuxExecutableInputRow()
                                .id(Self.advancedPathRowID)
                        }
                    } footer: {
                        if isAdvancedShown {
                            Text("Leave the path empty to find it automatically.")
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                    }
                    .connectionSetupListRowSurface()
                } else if showsSessionFields {
                    Section {
                        sessionNameInputRow(title: "Name")
                    } header: {
                        VoiceMuxSectionHeader("Session")
                    } footer: {
                        Text(sessionSectionFooter)
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .connectionSetupListRowSurface()
                }
            })
            // Advanced opens below the fold, the keyboard gone: its path is brought into view.
            .onChange(of: isAdvancedShown) { _, isShown in
                guard isShown else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation { proxy.scrollTo(Self.advancedPathRowID, anchor: .bottom) }
                }
            }
        }
        .disabled(isActionInProgress)
        .connectionSetupChrome(usesLibraryChrome: showsEditableServerFields)
        .onAppear {
            if opensAdvanced {
                isAdvancedExpanded = true
            }
            // A new server or session starts with typing, so its first field takes the keyboard, once: coming
            // back from a screen it pushed (Install on Server) leaves the focus where the user put it.
            if !hasFocusedOnOpen, let firstField = fieldFocusedOnOpen {
                hasFocusedOnOpen = true
                focusedField = firstField
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    submitIfPossible()
                } label: {
                    if isActionInProgress {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(primaryActionTitle)
                    }
                }
                .formConfirmationStyle()
                .disabled(!canSubmit || isActionInProgress)
                .accessibilityIdentifier("connection.save")
            }
        }
        .fileImporter(
            isPresented: $isPrivateKeyImporterPresented,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false,
            onCompletion: handlePrivateKeyImport
        )
        .navigationDestination(isPresented: publicKeyInstallIsPresented) {
            if let request = publicKeyInstallRequest {
                SSHPublicKeyInstallSheet(
                    draft: request.draft,
                    target: request.target,
                    setupSessionID: request.setupSessionID,
                    onPreflight: preflightPublicKeyInstallation,
                    onAppend: appendPublicKey,
                    onVerify: verifyPublicKeyInstallation,
                    onTrustHostKey: trustSetupHostKey,
                    onSuccess: { completion in
                        acceptPublicKeyInstallCompletion(completion)
                        publicKeyInstallRequest = nil
                    }
                )
            }
        }
    }

    @State private var isPrivateKeyImporterPresented = false

    private var publicKeyInstallIsPresented: Binding<Bool> {
        Binding(
            get: { publicKeyInstallRequest != nil },
            set: { isPresented in
                if !isPresented {
                    publicKeyInstallRequest = nil
                }
            }
        )
    }

    private func advance(from field: Field) {
        if let next = nextField(after: field) {
            focusedField = next
        } else {
            focusedField = nil
            submitIfPossible()
        }
    }

    private func nextField(after field: Field) -> Field? {
        switch field {
        case .displayName:
            return .host
        case .host:
            return .port
        case .port:
            return .username
        case .username:
            if showsAuthenticationFields {
                switch draft.authenticationKind {
                case .password:
                    return .password
                case .privateKey where shouldShowPrivateKeyPassphrase:
                    return .privateKeyPassphrase
                case .privateKey, .none:
                    break
                }
            }
            return fieldAfterAuthentication
        case .password, .privateKeyPassphrase:
            return fieldAfterAuthentication
        case .tmuxExecutablePath:
            return showsSessionFields ? .sessionName : nil
        case .sessionName:
            return nil
        }
    }

    /// The path field is hidden while Advanced is collapsed, so Next skips it.
    private var fieldAfterAuthentication: Field? {
        if showsEditableServerFields && isAdvancedShown { return .tmuxExecutablePath }
        return showsSessionFields ? .sessionName : nil
    }

    /// Save stays disabled while a path is invalid, so the paths are checked as
    /// they are typed and Advanced can't hide a problem.
    private var tmuxExecutablePathMessage: String? {
        validation.tmuxExecutablePath
            ?? TmuxConnectionDraftValidator.executablePathProblem(draft.tmuxExecutablePath)
    }

    private var sessionNameMessage: String? {
        validation.sessionName
    }

    private var hasExecutablePathProblem: Bool {
        tmuxExecutablePathMessage != nil
    }

    private var isAdvancedShown: Bool {
        isAdvancedExpanded || hasExecutablePathProblem
    }

    /// Opens and closes Advanced. Its fields follow as rows of the same section, lined up with the form's other
    /// fields; a disclosure group would indent them as if they were nested.
    private var advancedToggleRow: some View {
        Button {
            // The keyboard goes, so what opens isn't under it; `body` scrolls it into view.
            releaseKeyboard()
            withAnimation {
                // A collapse is ignored while a path's problem holds Advanced open, so correcting the
                // path doesn't close it mid-edit.
                isAdvancedExpanded = !isAdvancedShown || hasExecutablePathProblem
            }
        } label: {
            HStack {
                Text("Advanced")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(VoiceMuxFont.font(.footnote, weight: .bold))
                    .rotationEffect(.degrees(isAdvancedShown ? 90 : 0))
            }
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .accessibilityValue(isAdvancedShown ? "Expanded" : "Collapsed")
    }

    private func submitIfPossible() {
        guard canSubmit else {
            Haptic.error()
            return
        }
        Haptic.tap()
        dismissKeyboard()
        onConnect()
    }

    private var canSubmit: Bool {
        switch mode {
        case .newServer:
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: nil
            ) {
                return true
            }
            return false

        case .newWorkspace(let serverID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: nil
            ) {
                return true
            }
            return false

        case .editServer(let serverID, _, _):
            if case .valid = TmuxConnectionDraftValidator.validateServer(
                draft,
                existingServerID: serverID
            ) {
                return true
            }
            return false

        case .editWorkspace(let serverID, let workspaceID):
            if case .valid = TmuxConnectionDraftValidator.validateWorkspace(
                draft,
                serverID: serverID,
                existingWorkspaceID: workspaceID
            ) {
                return true
            }
            return false
        }
    }

    /// The field a new server or session form focuses when it opens. Editing leaves the keyboard down, since a
    /// change can be anywhere in the form.
    private var fieldFocusedOnOpen: Field? {
        switch mode {
        case .newServer:
            .displayName
        case .newWorkspace:
            .sessionName
        case .editServer, .editWorkspace:
            nil
        }
    }

    private var existingServerID: SavedServer.ID? {
        switch mode {
        case .newServer:
            return nil
        case .newWorkspace(let id):
            return id
        case .editServer(let id, _, _):
            return id
        case .editWorkspace(let id, _):
            return id
        }
    }

    private var existingWorkspaceID: SavedWorkspace.ID? {
        switch mode {
        case .newServer, .newWorkspace:
            return nil
        case .editServer(_, let reconnectWorkspaceID, _):
            return reconnectWorkspaceID
        case .editWorkspace(_, let id):
            return id
        }
    }

    private var navigationTitle: String {
        switch mode {
        case .newServer:
            "New Server"
        case .newWorkspace:
            "New Session"
        case .editServer:
            "Edit Server"
        case .editWorkspace:
            "Edit Session"
        }
    }

    private var showsEditableServerFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    private var showsServerSummary: Bool {
        switch mode {
        case .newServer, .editServer:
            false
        case .newWorkspace:
            showsServerSummaryForNewSession
        case .editWorkspace:
            true
        }
    }

    private var showsAuthenticationFields: Bool {
        switch mode {
        case .newServer, .editServer:
            true
        case .newWorkspace, .editWorkspace:
            false
        }
    }

    private var showsSessionFields: Bool {
        switch mode {
        case .newWorkspace, .editWorkspace:
            true
        case .newServer, .editServer:
            false
        }
    }

    /// What the server still needs while Add or Save is disabled; once it can be saved, what saving changes.
    private var serverSectionFooter: String? {
        switch mode {
        case .newServer:
            isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft)
        case .editServer:
            (isClosing ? nil : TmuxConnectionDraftValidator.serverSubmitHint(draft))
                ?? "Changes apply the next time you connect."
        case .newWorkspace, .editWorkspace:
            nil
        }
    }

    private var sessionSectionFooter: String {
        switch mode {
        case .newWorkspace:
            let naming = "Names a tmux session on this server. Reuse a name to attach to an existing session."
            guard let problem = backendProblems[draft.backend] else { return naming }
            let note = [problem.message(for: draft.backend), problem.detail].compactMap { $0 }
            return note.joined(separator: "\n") + "\n\n" + naming
        case .editWorkspace:
            return "Renaming applies the next time you connect."
        case .newServer, .editServer:
            return ""
        }
    }

    private func textInputRow(
        title: String,
        placeholder: String,
        keyPath: WritableKeyPath<TmuxConnectionDraft, String>,
        field: Field,
        validationMessage: String?,
        textInputAutocapitalization: TextInputAutocapitalization = .never,
        autocorrectionDisabled: Bool = true,
        keyboardType: UIKeyboardType = .default,
        submitLabel: SubmitLabel = .next,
        note: FieldNote? = nil,
        accessibilityIdentifier: String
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
            accessibilityIdentifier: accessibilityIdentifier,
            onSubmit: { advance(from: field) }
        )
    }

    private struct FieldNote {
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
    private func releaseKeyboard() {
        focusedField = nil
        dismissKeyboard()
    }

    private func tmuxExecutableInputRow() -> some View {
        textInputRow(
            title: "tmux Executable Path",
            placeholder: "Automatic",
            keyPath: \.tmuxExecutablePath,
            field: .tmuxExecutablePath,
            validationMessage: tmuxExecutablePathMessage,
            keyboardType: .URL,
            submitLabel: .go,
            note: executablePathNote(for: .tmux, path: draft.tmuxExecutablePath),
            accessibilityIdentifier: "connection.tmux-executable"
        )
    }

    private func sessionNameInputRow(title: String) -> some View {
        textInputRow(
            title: title,
            placeholder: "e.g. main, work",
            keyPath: \.sessionName,
            field: .sessionName,
            validationMessage: sessionNameMessage,
            submitLabel: .go,
            note: sessionNameNote,
            accessibilityIdentifier: "connection.session"
        )
    }

    /// tmux keeps a name with '.' or ':' with '_' in their place, and that's the name VoiceMux saves.
    private var sessionNameNote: FieldNote? {
        let name = draft.sessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = TmuxSessionName.kept(name)
        return kept == name ? nil : FieldNote(text: "tmux will name it \(kept).")
    }

    private func passwordInputRow(validationMessage: String?) -> some View {
        ConnectionTextInputRow(
            title: "Password",
            placeholder: isClosing ? "" : "Required",
            text: secureBinding(for: \.password),
            focus: $focusedField,
            field: .password,
            validationMessage: validationMessage,
            submitLabel: nextField(after: .password) == nil ? .go : .next,
            isSecure: true,
            accessibilityIdentifier: "connection.password",
            onSubmit: { advance(from: .password) }
        )
    }

    private func tailscaleAuthenticationRow() -> some View {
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
    private func privateKeyInputRows() -> some View {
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

    private func secureBinding(
        for keyPath: WritableKeyPath<TmuxConnectionDraft, String>
    ) -> Binding<String> {
        isClosing ? .constant("") : binding(for: keyPath)
    }

    /// Segmented at regular sizes; at accessibility sizes, where "Password", "Private Key" and "Tailscale SSH"
    /// clip to "Passw…", a menu.
    @ViewBuilder
    private var authenticationMethodPicker: some View {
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

    private var usesTmuxConfigBinding: Binding<Bool> {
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

    private var importedPrivateKeyTitle: String {
        if draft.secureEnclaveKey != nil {
            return "Secure Enclave key"
        }
        if !draft.privateKeyFileName.isEmpty {
            return draft.privateKeyFileName
        }
        return privateKeyInspection?.keyType.displayName ?? "Private key"
    }

    private var importedPrivateKeySubtitle: String {
        if let inspection = privateKeyInspection {
            return "\(inspection.keyType.displayName) \(inspection.publicFingerprint)"
        }
        return "Private key"
    }

    private var privateKeyInspection: SSHPrivateKeyInspection? {
        try? draft.privateKeyCredential.inspect()
    }

    private var shouldShowPrivateKeyPassphrase: Bool {
        guard draft.authenticationKind == .privateKey else {
            return false
        }
        return privateKeyInspection?.isEncrypted == true || !draft.privateKeyPassphrase.isEmpty
    }

    private func privateKeyEmptyRows() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            privateKeyActionButton(
                title: "Import Private Key",
                systemImage: "square.and.arrow.down",
                accessibilityIdentifier: "connection.private-key.import"
            ) {
                presentPrivateKeyImporter()
            }

            privateKeyActionDivider()

            privateKeyActionButton(
                title: "Paste Private Key",
                systemImage: "doc.on.clipboard",
                accessibilityIdentifier: "connection.private-key.paste"
            ) {
                pastePrivateKeyFromClipboard()
            }

            privateKeyActionDivider()

            if SecureEnclaveSSHKey.isSupported {
                privateKeyActionButton(
                    title: "Generate Secure Enclave Key",
                    systemImage: "lock.shield",
                    accessibilityIdentifier: "connection.private-key.generate-secure-enclave",
                    showsDeviceKeyInfo: true
                ) {
                    generateSecureEnclaveKey()
                }

                privateKeyActionDivider()
            }

            privateKeyActionButton(
                title: "Generate ED25519 Key",
                systemImage: "key.horizontal",
                accessibilityIdentifier: "connection.private-key.generate"
            ) {
                generatePrivateKey()
            }
        }
    }

    private func privateKeySelectedRows(_ inspection: SSHPrivateKeyInspection) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            privateKeySelectedSummary()

            privateKeySectionDivider()

            privateKeyCopyPublicKeyButton(inspection)

            privateKeySectionDivider()

            privateKeyInstallButton()

            privateKeySectionDivider()

            privateKeyChangeMenu()
        }
    }

    private func privateKeySelectedSummary() -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(importedPrivateKeyTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(importedPrivateKeySubtitle)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
            }

            Spacer(minLength: 12)

            if draft.secureEnclaveKey != nil {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyCopyPublicKeyButton(_ inspection: SSHPrivateKeyInspection) -> some View {
        Button {
            copyPublicKey(inspection.publicKeyLine)
        } label: {
            privateKeyOutcomeLabel(
                title: "Copy Public Key",
                subtitle: "Add to ~/.ssh/authorized_keys on the server",
                systemImage: "doc.on.doc",
                outcome: publicKeyCopyMessage.map { message in
                    PrivateKeyActionOutcome(
                        message: message,
                        systemImage: "checkmark",
                        style: AnyShapeStyle(.secondary),
                        accessibilityIdentifier: "connection.private-key.copy-status"
                    )
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.copy-public")
    }

    private func privateKeyInstallButton() -> some View {
        let target: SSHPublicKeyInstallTarget?
        do {
            target = try publicKeyInstallTarget(draft)
        } catch {
            target = nil
        }
        let outcome: PrivateKeyActionOutcome? = if let confirmation = publicKeyInstallConfirmation,
                                                   let target,
                                                   confirmation.matches(target) {
            PrivateKeyActionOutcome(
                message: confirmation.success.message,
                systemImage: "checkmark.circle.fill",
                style: AnyShapeStyle(.green),
                accessibilityIdentifier: "connection.private-key.install-status"
            )
        } else {
            nil
        }

        return Button {
            dismissKeyboard()
            guard let target, let setupSessionID else { return }
            publicKeyInstallRequest = SSHPublicKeyInstallRequest(
                draft: draft,
                target: target,
                setupSessionID: setupSessionID
            )
        } label: {
            privateKeyOutcomeLabel(
                title: "Install on Server",
                subtitle: "Add this public key using a one-time password",
                systemImage: "square.and.arrow.down.on.square",
                outcome: outcome
            )
        }
        .buttonStyle(.plain)
        .disabled(isActionInProgress || target == nil || setupSessionID == nil)
        .accessibilityIdentifier("connection.private-key.install")
    }

    private func privateKeyOutcomeLabel(
        title: String,
        subtitle: String,
        systemImage: String,
        outcome: PrivateKeyActionOutcome?
    ) -> some View {
        ConnectionActionRowLabel(title: title, subtitle: subtitle, systemImage: systemImage, outcome: outcome)
    }

    private func acceptPublicKeyInstallCompletion(
        _ completion: SSHPublicKeyInstallCompletion
    ) {
        let activeTarget: SSHPublicKeyInstallTarget
        do {
            activeTarget = try publicKeyInstallTarget(draft)
        } catch {
            return
        }
        guard completion.matchesActiveSetup(
            target: activeTarget,
            setupSessionID: setupSessionID
        ) else {
            return
        }
        publicKeyInstallConfirmation = SSHPublicKeyInstallConfirmation(
            success: completion.success,
            target: completion.target
        )
    }

    private func privateKeyChangeMenu() -> some View {
        Menu {
            Button {
                presentPrivateKeyImporter()
            } label: {
                Label("Import Different Key", systemImage: "square.and.arrow.down")
            }

            Button {
                pastePrivateKeyFromClipboard()
            } label: {
                Label("Paste Different Key", systemImage: "doc.on.clipboard")
            }

            Button {
                generatePrivateKey()
            } label: {
                Label("Generate New ED25519 Key", systemImage: "key.horizontal")
            }

            if SecureEnclaveSSHKey.isSupported {
                Button {
                    generateSecureEnclaveKey()
                } label: {
                    Label("Generate Secure Enclave Key", systemImage: "lock.shield")
                }
            }

            Button(role: .destructive) {
                removePrivateKey()
            } label: {
                Label("Remove Private Key", systemImage: "trash")
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "ellipsis.circle")
                    .font(VoiceMuxFont.font(.body, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Change Key")
                        .foregroundStyle(.primary)

                    Text("Import, paste, generate, remove")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }

                Spacer(minLength: 12)

                Image(systemName: "chevron.up.chevron.down")
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("connection.private-key.change")
    }

    private func privateKeyPassphraseRow() -> some View {
        ConnectionTextInputRow(
            title: "Key Passphrase",
            placeholder: isClosing ? "" : "Required for encrypted keys",
            text: secureBinding(for: \.privateKeyPassphrase),
            focus: $focusedField,
            field: .privateKeyPassphrase,
            validationMessage: validation.privateKeyPassphrase,
            submitLabel: nextField(after: .privateKeyPassphrase) == nil ? .go : .next,
            isSecure: true,
            accessibilityIdentifier: "connection.private-key.passphrase",
            onSubmit: { advance(from: .privateKeyPassphrase) }
        )
    }

    /// `showsDeviceKeyInfo` adds the info button about keys made on this device, apart from the row's own tap.
    private func privateKeyActionButton(
        title: String,
        systemImage: String,
        accessibilityIdentifier: String,
        isDestructive: Bool = false,
        showsDeviceKeyInfo: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemImage)
                        .font(VoiceMuxFont.font(.body, weight: .semibold))
                        .foregroundStyle(isDestructive ? Color.red : Color.secondary)
                        .frame(width: 22)

                    Text(title)
                        .foregroundStyle(isDestructive ? Color.red : Color.primary)
                        .lineLimit(1)

                    Spacer(minLength: 12)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(accessibilityIdentifier)

            if showsDeviceKeyInfo {
                DeviceKeyInfoButton()
            }
        }
    }

    private func privateKeyActionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
            .padding(.leading, 34)
    }

    private func privateKeySectionDivider() -> some View {
        Rectangle()
            .fill(LibraryHomePalette.separator)
            .frame(height: 1)
    }

    private func presentPrivateKeyImporter() {
        privateKeyImportError = nil
        dismissKeyboard()
        isPrivateKeyImporterPresented = true
    }

    private func handlePrivateKeyImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let hasScopedAccess = url.startAccessingSecurityScopedResource()
            defer {
                if hasScopedAccess {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= SSHPrivateKeyInspector.maxByteCount else {
                throw SSHPrivateKeyInspectionError.tooLarge
            }
            guard let pem = String(data: data, encoding: .utf8) else {
                throw SSHPrivateKeyInspectionError.invalidOpenSSHPrivateKey
            }

            let inspection = try SSHPrivateKeyInspector.inspect(pem)
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.secureEnclaveKey = nil
                draft.privateKeyPEM = inspection.normalizedPEM
                draft.privateKeyFileName = url.lastPathComponent
                draft.privateKeyPassphrase = ""
            }
        } catch {
            if let error = error as? SSHPrivateKeyInspectionError {
                privateKeyImportError = error.localizedDescription
            } else {
                privateKeyImportError = "Private key could not be imported."
            }
        }
    }

    private func removePrivateKey() {
        privateKeyImportError = nil
        publicKeyCopyMessage = nil
        Haptic.tap()
        onChange { draft in
            draft.secureEnclaveKey = nil
            draft.privateKeyPEM = ""
            draft.privateKeyFileName = ""
            draft.privateKeyPassphrase = ""
        }
    }

    private func pastePrivateKeyFromClipboard() {
        guard let pem = UIPasteboard.general.string else {
            privateKeyImportError = "Clipboard does not contain a private key."
            Haptic.error()
            return
        }

        do {
            let inspection = try SSHPrivateKeyInspector.inspect(pem)
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            Haptic.tap()
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.secureEnclaveKey = nil
                draft.privateKeyPEM = inspection.normalizedPEM
                draft.privateKeyFileName = "Pasted private key"
                draft.privateKeyPassphrase = ""
            }
        } catch {
            if let error = error as? SSHPrivateKeyInspectionError {
                privateKeyImportError = error.localizedDescription
            } else {
                privateKeyImportError = "Clipboard private key could not be read."
            }
            Haptic.error()
        }
    }

    private func generateSecureEnclaveKey() {
        do {
            let key = try SecureEnclaveSSHKey.generate()
            privateKeyImportError = nil
            publicKeyCopyMessage = nil
            onChange { draft in
                draft.authenticationKind = .privateKey
                draft.privateKeyPEM = ""
                draft.privateKeyPassphrase = ""
                draft.privateKeyFileName = ""
                draft.secureEnclaveKey = key
            }
            Haptic.tap()
        } catch {
            privateKeyImportError = error.localizedDescription
            Haptic.error()
        }
    }

    private func generatePrivateKey() {
        let generated = SSHPrivateKeyInspector.generateEd25519()
        privateKeyImportError = nil
        publicKeyCopyMessage = nil
        Haptic.tap()
        onChange { draft in
            draft.authenticationKind = .privateKey
            draft.secureEnclaveKey = nil
            draft.privateKeyPEM = generated.privateKeyPEM
            draft.privateKeyFileName = "Generated ED25519 key"
            draft.privateKeyPassphrase = ""
        }
    }

    private func copyPublicKey(_ publicKeyLine: String) {
        UIPasteboard.general.string = publicKeyLine
        publicKeyCopyMessage = "Copied"
        releaseKeyboard()
        Haptic.tap()
    }

    @ViewBuilder
    private func fieldValidationMessage(_ message: String?) -> some View {
        if let message {
            Text(message)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(.red)
        }
    }
}

private extension ConnectionSetupView {
    var primaryActionTitle: String {
        switch mode {
        case .newServer:
            "Add"
        case .newWorkspace:
            "Start"
        case .editServer(_, let reconnectWorkspaceID, let unsavedReconnect):
            reconnectWorkspaceID == nil && unsavedReconnect == nil ? "Save" : "Connect"
        case .editWorkspace:
            "Save"
        }
    }
}

private struct ConnectionServerSummaryRow: View {
    let draft: TmuxConnectionDraft

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(VoiceMuxFont.font(.callout, weight: .semibold))
                .foregroundStyle(LibraryHomePalette.rowIconForeground)
                .frame(width: 30, height: 30)
                .background(LibraryHomePalette.rowIconSurface, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 4) {
                Text(draft.displayName)
                    .font(VoiceMuxFont.headline)
                    .lineLimit(1)

                Text("\(draft.username)@\(draft.host)\(draft.resolvedPort.map { $0 == TmuxConnectionDraft.defaultPort ? "" : ":\($0)" } ?? ":\(draft.port)")")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
}

extension View {
    /// Runs `action` when someone pulls down this sheet while `interactiveDismissDisabled` holds it, so the sheet can
    /// ask what to do, as iOS's own forms do. SwiftUI only reports dismissals that happen.
    func onSheetDismissAttempt(_ action: @escaping () -> Void) -> some View {
        background(SheetDismissAttemptObserver(action: action))
    }
}

/// UIKit tells a sheet's presentation controller delegate about a refused pull. SwiftUI owns that delegate, so the
/// observer puts a proxy in front of it that reports the attempt and passes every other call on, which keeps SwiftUI's
/// own handling, such as running the sheet's `onDismiss`.
private struct SheetDismissAttemptObserver: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Observer {
        Observer(action: action)
    }

    func updateUIViewController(_ observer: Observer, context: Context) {
        observer.action = action
    }

    final class Observer: UIViewController {
        var action: () -> Void
        /// The presentation controller holds its delegate weakly.
        private var proxy: DismissAttemptProxy?

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // The sheet's presentation controller belongs to the outermost controller of its content.
            var root: UIViewController = self
            while let parent = root.parent {
                root = parent
            }
            guard let presentation = root.presentationController,
                  !(presentation.delegate is DismissAttemptProxy)
            else { return }
            let proxy = DismissAttemptProxy(forwardingTo: presentation.delegate) { [weak self] in
                self?.action()
            }
            presentation.delegate = proxy
            self.proxy = proxy
        }
    }

    final class DismissAttemptProxy: NSObject, UIAdaptivePresentationControllerDelegate {
        /// Set once, in init. The Objective-C overrides below read it outside the main actor's view, and a weak
        /// reference is safe to read from any thread.
        nonisolated(unsafe) private weak var forwardee: (any UIAdaptivePresentationControllerDelegate)?
        private let onAttempt: () -> Void

        init(forwardingTo forwardee: (any UIAdaptivePresentationControllerDelegate)?, onAttempt: @escaping () -> Void) {
            self.forwardee = forwardee
            self.onAttempt = onAttempt
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            onAttempt()
            forwardee?.presentationControllerDidAttemptToDismiss?(presentationController)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || forwardee?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            forwardee?.responds(to: selector) == true ? forwardee : super.forwardingTarget(for: selector)
        }
    }
}
