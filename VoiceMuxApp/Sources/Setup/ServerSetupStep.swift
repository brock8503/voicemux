import Observation
import SwiftUI

/// Setup's step 1: a server over SSH. It drives the root model's own new-server setup, so validation, the key's
/// storage and host-key trust are Add Server's, then checks the sign-in and looks for tmux. One page in the full
/// wizard; three (where, key, check) as Settings' focused Server wizard.
@Observable @MainActor final class ServerSetupStep: SetupStep, SetupServerProviding, SetupStepEnding, SetupStepBusy {
    let id = SetupStepID.server
    let title = "Server"
    let settingsRowTitle = "Set up a server…"
    var canSkip: Bool { true }
    var settingsBadge: String? { context.model.library.servers.isEmpty ? "not set up" : nil }

    /// What stops Connect, as the page shows it.
    enum Issue: Equatable {
        case trust(SSHHostKeyTrustChallenge)
        case message(String)
    }

    @ObservationIgnored let context: SetupContext
    private var model: VoiceMuxRootModel { context.model }

    /// The setup this step began, while it is open.
    private(set) var setupSessionID: UUID?
    /// Another setup (an Add Server sheet) was open, so this one couldn't begin.
    private(set) var isBlockedByAnotherSetup = false
    private(set) var isConnecting = false
    private(set) var check: ServerSetupCheck?
    private(set) var connectedServerID: SavedServer.ID?
    private(set) var connectedServerName: String?
    /// The draft as it was saved, shown once the setup has closed.
    private(set) var savedDraft: TmuxConnectionDraft?
    private(set) var keyProblem: String?
    var installRequest: InstallRequest?
    private(set) var installResult: SSHPublicKeyInstallSuccess?

    struct InstallRequest: Identifiable {
        let id = UUID()
        let draft: TmuxConnectionDraft
        let target: SSHPublicKeyInstallTarget
        let setupSessionID: UUID
    }

    init(context: SetupContext) {
        self.context = context
    }

    // MARK: The setup

    var draft: TmuxConnectionDraft {
        model.connectionSetup?.draft ?? savedDraft ?? TmuxConnectionDraft()
    }

    /// Ours while it's open and its id is the model's.
    private var ownsSetup: Bool {
        setupSessionID != nil && model.setupSessionID == setupSessionID
    }

    var isSaved: Bool { connectedServerID != nil }

    /// Saving, or checking what was saved.
    var isBusy: Bool { isConnecting || (isSaved && check == nil) }

    enum Primary: Equatable {
        case connect(busy: Bool)
        case `continue`(busy: Bool)
    }

    /// Connect until the server is saved; then Continue, busy until the check is in.
    static func primary(isSaved: Bool, isChecked: Bool, isConnecting: Bool) -> Primary {
        isSaved ? .continue(busy: !isChecked) : .connect(busy: isConnecting)
    }

    var issue: Issue? {
        guard ownsSetup, let setup = model.connectionSetup else { return nil }
        return Self.issue(for: setup)
    }

    /// The host key to trust, else the first thing to fix, as Add Server reports it.
    static func issue(for setup: VoiceMuxRootModel.ConnectionSetupState) -> Issue? {
        switch setup.submissionIssue {
        case .hostKeyTrustRequired(let challenge): return .trust(challenge)
        case .verificationFailed(let message): return .message(message)
        case .saveFailed: return .message("Your details are still here. Try again.")
        case .credentialMissing, nil: break
        }
        let validation = setup.validation
        return [validation.host, validation.username, validation.port, validation.privateKey, validation.displayName]
            .compactMap { $0 }.first.map(Issue.message)
    }

    /// Begins a new server's setup for the wizard, with a key made for it, the first time a page shows.
    func begin() {
        guard setupSessionID == nil, !isSaved else { return }
        guard model.beginNewServer(inWizard: true) else {
            isBlockedByAnotherSetup = true
            VoiceMuxLog.info(.settings, "setup.serverBlocked")
            return
        }
        isBlockedByAnotherSetup = false
        setupSessionID = model.setupSessionID
        makeKey()
    }

    func update(_ mutation: (inout TmuxConnectionDraft) -> Void) {
        guard ownsSetup else { return }
        keyProblem = nil
        model.updateDraft(mutation)
    }

    /// A Secure Enclave key where the device has one, else an ED25519 key, as Add Server makes them.
    private func makeKey() {
        guard draft.secureEnclaveKey == nil, draft.privateKeyPEM.isEmpty else { return }
        if SecureEnclaveSSHKey.isSupported {
            do {
                let key = try SecureEnclaveSSHKey.generate()
                update {
                    $0.authenticationKind = .privateKey
                    $0.privateKeyPEM = ""
                    $0.privateKeyPassphrase = ""
                    $0.privateKeyFileName = ""
                    $0.secureEnclaveKey = key
                }
                return
            } catch {
                // No passcode, or the Enclave refused: an ED25519 key in the keychain instead.
                VoiceMuxLog.warning(.settings, "setup.secureEnclaveKeyFailed", [:], error: error)
            }
        }
        let generated = SSHPrivateKeyInspector.generateEd25519()
        update {
            $0.authenticationKind = .privateKey
            $0.secureEnclaveKey = nil
            $0.privateKeyPEM = generated.privateKeyPEM
            $0.privateKeyFileName = "Generated ED25519 key"
            $0.privateKeyPassphrase = ""
        }
    }

    var keyLabel: String {
        if draft.secureEnclaveKey != nil { return "Secure Enclave · new" }
        return draft.privateKeyPEM.isEmpty ? "None" : "ED25519 · new"
    }

    var canConnect: Bool {
        ownsSetup && !isConnecting
            && !draft.host.trimmingCharacters(in: .whitespaces).isEmpty
            && !draft.username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Saves the server as Add Server does, then checks it: discovery for tmux, and its version.
    func connect() async {
        guard canConnect else { return }
        if draft.displayName.trimmingCharacters(in: .whitespaces).isEmpty {
            let host = TmuxConnectionDraft.savedHost(draft.host)
            update { $0.displayName = host }
        }
        let snapshot = draft
        isConnecting = true
        defer { isConnecting = false }
        guard let serverID = await model.saveAndConnect() else {
            if let issue {
                VoiceMuxLog.info(.settings, "setup.serverNotConnected", ["reason": Self.reason(issue)])
            }
            return
        }
        savedDraft = snapshot
        setupSessionID = nil
        recordConnected(
            serverID, name: model.library.servers.first { $0.id == serverID }?.displayName ?? snapshot.displayName
        )
        await model.refreshSessionsAndWait(for: serverID)
        let version = await model.tmuxVersion(for: serverID)
        check = ServerSetupCheck.from(
            discovery: model.sessionDiscovery(for: serverID).tmux,
            user: snapshot.username.trimmingCharacters(in: .whitespaces),
            version: version
        )
        VoiceMuxLog.info(.settings, "setup.serverChecked", ["tmux": check.map { Self.label($0.tmux) } ?? "unknown"])
    }

    /// The server is saved: Done opens it, and the run's later steps start on it.
    func recordConnected(_ id: SavedServer.ID, name: String) {
        connectedServerID = id
        connectedServerName = name
        context.run.serverConnected(id)
    }

    func trust(_ challenge: SSHHostKeyTrustChallenge) {
        guard model.trustNewServerHostKey(challenge, setupSessionID: setupSessionID) else { return }
        Task { await connect() }
    }

    func dismissTrust(_ challenge: SSHHostKeyTrustChallenge) {
        model.dismissSetupSubmissionIssue(.hostKeyTrustRequired(challenge))
    }

    func requestInstall() {
        guard ownsSetup, let setupSessionID else { return }
        do {
            let target = try model.publicKeyInstallTarget(for: draft)
            keyProblem = nil
            installRequest = InstallRequest(draft: draft, target: target, setupSessionID: setupSessionID)
        } catch {
            keyProblem = "Fill in the host and user first."
        }
    }

    func installed(_ completion: SSHPublicKeyInstallCompletion) {
        installRequest = nil
        guard completion.setupSessionID == setupSessionID else { return }
        installResult = completion.success
    }

    /// Skipped or passed: an unsaved server's setup goes at once, since an open one keeps voice and Add Server off.
    /// A saved server stays, for Done.
    func stepConcluded(_ outcome: SetupOutcome) {
        guard ownsSetup, !isSaved else { return }
        model.cancelSetup()
        setupSessionID = nil
        installRequest = nil
    }

    /// Cancels an unsaved server, then starts afresh: Settings keeps one step for its row, for each focused run.
    func wizardClosed() {
        if ownsSetup, !isSaved { model.cancelSetup() }
        setupSessionID = nil
        isBlockedByAnotherSetup = false
        check = nil
        connectedServerID = nil
        connectedServerName = nil
        savedDraft = nil
        keyProblem = nil
        installRequest = nil
        installResult = nil
    }

    // MARK: Pages

    func pageCount(in mode: SetupMode) -> Int { mode == .full ? 1 : 3 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        let pages: [ServerSetupPage.Part] = mode == .full ? [.all] : [.where, .key, .check]
        let part = pages[min(index, pages.count - 1)]
        let content = AnyView(ServerSetupPage(step: self, part: part))
        let primary: SetupButton
        switch part {
        case .where:
            primary = SetupButton(title: "Next", isEnabled: canConnect || isSaved) { actions.next() }
        case .key:
            primary = SetupButton(title: "Next", isEnabled: !isBlockedByAnotherSetup) { actions.next() }
        case .all, .check:
            switch Self.primary(isSaved: isSaved, isChecked: check != nil, isConnecting: isConnecting) {
            case .continue(let busy):
                primary = SetupButton(title: "Continue", isBusy: busy) { actions.finishStep() }
            case .connect(let busy):
                primary = SetupButton(title: "Connect", isEnabled: canConnect, isBusy: busy) { [self] in
                    Task { await connect() }
                }
            }
        }
        return SetupPage(
            identifier: "setup.page.server.\(part.rawValue)", content: content, primary: primary, scrollsItself: true
        )
    }

    func doneSummary() -> String {
        Self.summary(name: connectedServerName ?? draft.displayName, host: TmuxConnectionDraft.savedHost(draft.host))
    }

    static func summary(name: String, host: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return "\(trimmed.isEmpty ? host : trimmed) over SSH"
    }

    private static func reason(_ issue: Issue) -> String {
        switch issue {
        case .trust: "hostKey"
        case .message: "verification"
        }
    }

    private static func label(_ tmux: ServerSetupCheck.Tmux) -> String {
        switch tmux {
        case .found: "found"
        case .missing: "missing"
        case .unknown: "unknown"
        }
    }
}

/// The step's page: all of it in the full wizard, one part of it in each focused page.
struct ServerSetupPage: View {
    enum Part: String {
        case all = "connect"
        case `where`
        case key
        case check
    }

    @Bindable var step: ServerSetupStep
    let part: Part

    private var subtitle: String {
        SecureEnclaveSSHKey.isSupported
            ? "Where your tmux runs. VoiceMux keeps the key on this phone, in the Secure Enclave."
            : "Where your tmux runs. VoiceMux keeps the key on this phone."
    }

    /// The fields, in order, for the keyboard's Next.
    enum Field: Hashable { case host, user, port }

    @FocusState private var focused: Field?

    var body: some View {
        ScrollViewReader { proxy in
            form
                // The check's rows come in under the fields: scrolled to, so they're seen.
                .onChange(of: step.check != nil) { _, checked in
                    guard checked else { return }
                    focused = nil
                    withAnimation { proxy.scrollTo(Self.checkID, anchor: .top) }
                }
                // A port typed after the host ("example.com:2222") moves to Port as the host is left.
                .onChange(of: focused) { old, _ in if old == .host { step.update { $0.movePortOutOfHost() } } }
        }
        .onAppear { step.begin() }
    }

    private static let checkID = "setup.server.check"

    private var form: some View {
        Form {
            Section {
                SetupPageHeading(systemImage: "server.rack", title: "Connect a server", subtitle: subtitle)
                    .padding(.horizontal, 16)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if step.isBlockedByAnotherSetup {
                Section {
                    problem("Finish or close the server you're adding first.")
                }
                .homeListRowSurface()
            } else {
                if part == .all || part == .where { fields }
                if part == .all || part == .key { key }
                if part == .all || part == .check { checkRows }
                if let message = errorMessage {
                    Section {
                        problem(message)
                    }
                    .homeListRowSurface()
                }
            }
        }
        .libraryHomeGroupedScrollBackground()
        .alert(trustTitle, isPresented: trustAlertIsShown, presenting: trustChallenge) { challenge in
            Button("Cancel", role: .cancel) { step.dismissTrust(challenge) }
            if let trust = ErrorCopy.HostKey(challenge).trust { Button(trust) { step.trust(challenge) } }
        } message: { challenge in
            Text(sshHostKeyTrustMessage(for: challenge))
        }
        .sheet(item: $step.installRequest) { request in
            NavigationStack {
                SSHPublicKeyInstallSheet(
                    draft: request.draft,
                    target: request.target,
                    setupSessionID: request.setupSessionID,
                    onPreflight: { try await step.context.model.preflightPublicKeyInstallation($0, setupSessionID: request.setupSessionID) },
                    onAppend: { try await step.context.model.appendPublicKey($0, password: $1, setupSessionID: request.setupSessionID) },
                    onVerify: { try await step.context.model.verifyPublicKeyInstallation($0, setupSessionID: request.setupSessionID) },
                    onTrustHostKey: { try step.context.model.trustSetupHostKey($0, setupSessionID: request.setupSessionID) },
                    onSuccess: { step.installed($0) }
                )
            }
        }
    }

    private var errorMessage: String? {
        if let keyProblem = step.keyProblem { return keyProblem }
        if case .message(let message)? = step.issue { return message }
        return nil
    }

    private var trustChallenge: SSHHostKeyTrustChallenge? {
        if case .trust(let challenge)? = step.issue { return challenge }
        return nil
    }
    private var trustTitle: String { trustChallenge.map { ErrorCopy.HostKey($0).title } ?? "" }

    private var trustAlertIsShown: Binding<Bool> {
        Binding(
            get: { trustChallenge != nil && !step.isConnecting },
            set: { shown in if !shown, let challenge = trustChallenge { step.dismissTrust(challenge) } }
        )
    }

    private func problem(_ message: String) -> some View {
        Text(message)
            .font(VoiceMuxFont.subheadline)
            .foregroundStyle(ErrorSeverity.error.text)
            .accessibilityIdentifier("setup.server.error")
    }

    private var fields: some View {
        Section {
            field("IP or Hostname", .host, identifier: "setup.server.host", text: \.host, keyboard: .URL)
            field("User", .user, identifier: "setup.server.user", text: \.username)
            field("Port", .port, identifier: "setup.server.port", placeholder: "22", text: \.port, keyboard: .numbersAndPunctuation)
        } header: {
            VoiceMuxSectionHeader("Server")
        }
        .homeListRowSurface()
        .disabled(step.isSaved || step.isConnecting)
    }

    private func field(
        _ title: String, _ field: Field, identifier: String, placeholder: String = "Required",
        text: WritableKeyPath<TmuxConnectionDraft, String>, keyboard: UIKeyboardType = .default
    ) -> some View {
        ConnectionTextInputRow(
            title: title,
            placeholder: placeholder,
            text: Binding(
                get: { step.draft[keyPath: text] },
                set: { value in step.update { $0[keyPath: text] = value } }
            ),
            focus: $focused,
            field: field,
            validationMessage: nil,
            keyboardType: keyboard,
            submitLabel: field == .port ? .done : .next,
            accessibilityIdentifier: identifier,
            onSubmit: {
                focused = [Field.host: .user, .user: .port][field]
                // From the last field Return connects, as Add Server's adds (the focused wizard's first page: Next).
                if field == .port, part == .all, step.canConnect { Task { await step.connect() } }
            }
        )
    }

    private var key: some View {
        Section {
            LabeledContent("Key", value: step.keyLabel)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("setup.server.key")
            Button {
                step.requestInstall()
            } label: {
                ConnectionActionRowLabel(
                    title: "Install on Server",
                    subtitle: "Add this public key using a one-time password",
                    systemImage: "square.and.arrow.down.on.square",
                    outcome: step.installResult.map {
                        ConnectionActionOutcome(
                            message: $0.message, systemImage: "checkmark.circle.fill", style: AnyShapeStyle(.green),
                            accessibilityIdentifier: "setup.server.install-status"
                        )
                    }
                )
            }
            .buttonStyle(.plain)
            .disabled(step.isSaved || step.isConnecting)
            .accessibilityIdentifier("setup.server.install")
        } header: {
            VoiceMuxSectionHeader("Authentication")
        } footer: {
            Text("Add this key to the server's authorized_keys: Install on Server does it with your password, once.")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }

    @ViewBuilder
    private var checkRows: some View {
        if let check = step.check {
            Section {
                checkRow(check.connectedLine, ok: true, identifier: "setup.server.check.connected")
                checkRow(check.tmuxLine, ok: check.tmux != .missing && check.tmux != .unknown,
                         identifier: "setup.server.check.tmux")
            } header: {
                VoiceMuxSectionHeader("Check")
            } footer: {
                if check.tmux == .missing {
                    Text("Install tmux on the server; VoiceMux finds it the next time you open the server.")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
            .homeListRowSurface()
            .id(Self.checkID)
        }
    }

    private func checkRow(_ text: String, ok: Bool, identifier: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark" : "exclamationmark.triangle")
                .foregroundStyle(ok ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                .accessibilityHidden(true)
            Text(text).font(VoiceMuxFont.fixed(14))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}
