import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SSHPublicKeyInstallRequest: Identifiable {
    let id = UUID()
    let draft: TmuxConnectionDraft
    let target: SSHPublicKeyInstallTarget
    let setupSessionID: UUID
}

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
    /// Why saving failed, or that a saved credential is gone: at the top, with the form kept.
    var notice: ConnectionSetupNotice?
    var onDismissNotice: () -> Void = {}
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

        /// What UI tests find the field by.
        var accessibilityIdentifier: String {
            switch self {
            case .displayName: "connection.name"
            case .host: "connection.host"
            case .port: "connection.port"
            case .username: "connection.username"
            case .tmuxExecutablePath: "connection.tmux-executable"
            case .password: "connection.password"
            case .privateKeyPassphrase: "connection.private-key.passphrase"
            case .sessionName: "connection.session"
            }
        }
    }

    @State var privateKeyImportError: String?
    @State var publicKeyCopyMessage: String?
    @State var publicKeyInstallRequest: SSHPublicKeyInstallRequest?
    @State var publicKeyInstallConfirmation: SSHPublicKeyInstallConfirmation?
    @State var isAdvancedExpanded = false
    @FocusState var focusedField: Field?
    @State private var hasFocusedOnOpen = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    var body: some View {
        ScrollViewReader { proxy in
            Form(content: {
                if let notice { noticeSection(notice) }

                if showsEditableServerFields {
                    Section {
                        textInputRow(
                            title: "Name",
                            placeholder: "Required",
                            keyPath: \.displayName,
                            field: .displayName,
                            validationMessage: validation.displayName,
                            textInputAutocapitalization: .never,
                            autocorrectionDisabled: false
                        )

                        textInputRow(
                            title: "IP or Hostname",
                            placeholder: "Required",
                            keyPath: \.host,
                            field: .host,
                            validationMessage: validation.host,
                            keyboardType: .URL
                        )

                        textInputRow(
                            title: "Port",
                            placeholder: "22",
                            keyPath: \.port,
                            field: .port,
                            validationMessage: validation.port,
                            keyboardType: .numbersAndPunctuation
                        )

                        textInputRow(
                            title: "User",
                            placeholder: "Required",
                            keyPath: \.username,
                            field: .username,
                            validationMessage: validation.username,
                            submitLabel: nextField(after: .username) == nil ? .go : .next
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

                    // Last, so the form Advanced opens on is laid out as without it.
                    if DebugShare.isAvailable() { debugShareSection }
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
            .onChange(of: notice) { _, notice in
                guard notice != nil else { return }
                withAnimation { proxy.scrollTo(Self.noticeRowID, anchor: .top) }
            }
            // Advanced opens below the fold, the keyboard gone: its path is brought into view.
            .onChange(of: isAdvancedShown) { _, isShown in
                guard isShown else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    withAnimation { proxy.scrollTo(Self.advancedPathRowID, anchor: .bottom) }
                }
            }
            // A port typed after the host ("example.com:2222") moves to Port as the host is left.
            .onChange(of: focusedField) { old, _ in if old == .host { onChange { $0.movePortOutOfHost() } } }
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
            // An edit saves as its form closes, so only the forms that add or connect have a button for it.
            if !mode.savesOnClose {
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

    @State var isPrivateKeyImporterPresented = false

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

    func advance(from field: Field) {
        if let next = nextField(after: field) {
            focusedField = next
        } else {
            focusedField = nil
            submitIfPossible()
        }
    }

    func nextField(after field: Field) -> Field? {
        switch field {
        case .displayName:
            return .host
        case .host:
            return .port
        case .port:
            return .username
        case .username:
            return fieldAfterUsername
        case .password, .privateKeyPassphrase:
            return fieldAfterAuthentication
        case .tmuxExecutablePath:
            return showsSessionFields ? .sessionName : nil
        case .sessionName:
            return nil
        }
    }

    /// After the username: the password or the key's passphrase when shown, else what follows them.
    private var fieldAfterUsername: Field? {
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
    }

    /// The path field is hidden while Advanced is collapsed, so Next skips it.
    private var fieldAfterAuthentication: Field? {
        if showsEditableServerFields && isAdvancedShown { return .tmuxExecutablePath }
        return showsSessionFields ? .sessionName : nil
    }

    /// Save stays disabled while a path is invalid, so the paths are checked as
    /// they are typed and Advanced can't hide a problem.
    var tmuxExecutablePathMessage: String? {
        validation.tmuxExecutablePath
            ?? TmuxConnectionDraftValidator.executablePathProblem(draft.tmuxExecutablePath)
    }

    var sessionNameMessage: String? {
        validation.sessionName
    }

    var hasExecutablePathProblem: Bool {
        tmuxExecutablePathMessage != nil
    }

    var isAdvancedShown: Bool {
        isAdvancedExpanded || hasExecutablePathProblem
    }
}

private extension ConnectionSetupView {
    var primaryActionTitle: String {
        switch mode {
        case .newServer:
            "Add"
        case .newWorkspace:
            "Start"
        case .editServer, .editWorkspace:
            // Shown only for an edit that connects: one that doesn't saves as its form closes.
            "Connect"
        }
    }
}

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
}
