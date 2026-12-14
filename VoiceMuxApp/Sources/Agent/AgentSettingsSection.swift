import SwiftUI

/// What Settings needs from the app to read and save the agent's configuration.
struct AgentSettingsActions: Sendable {
    var configuration: @MainActor @Sendable () -> AgentConfiguration?
    var hasStoredSecret: @MainActor @Sendable () async -> Bool
    var save: @MainActor @Sendable (AgentConfiguration, AgentSecretEdit) async throws -> Void
    /// Removes only the stored secret, leaving the stored configuration as it is.
    var removeSecret: @MainActor @Sendable () async throws -> Void
}

private struct AgentSettingsActionsKey: EnvironmentKey {
    static let defaultValue: AgentSettingsActions? = nil
}

extension EnvironmentValues {
    var agentSettingsActions: AgentSettingsActions? {
        get { self[AgentSettingsActionsKey.self] }
        set { self[AgentSettingsActionsKey.self] = newValue }
    }
}

/// The Settings "Agent" section: which agent to talk to, where to get its token, and whether it may type freely.
/// The ElevenLabs section, with the API key, follows it.
struct AgentSettingsSection: View {
    /// The section's id in Settings, for Settings to open scrolled to it (the drawer's set-up hint).
    static let scrollAnchor = "settings.agent"

    @Environment(\.agentSettingsActions) private var actions
    /// Settings' "Let the agent type freely", saved with the terminal settings; nil leaves the switch out.
    var typesFreely: Binding<Bool>?
    /// Settings' "Set up voice…", first in the section.
    var leadingRow: AnyView?
    /// The saved configuration. The fields follow it when it changes, as when the Voice setup wizard saves an
    /// Agent ID while Settings sits under it; a Save from fields loaded before would otherwise put the old one back.
    var storedConfiguration: AgentConfiguration?
    /// The saved configuration couldn't be read: the section says so at its top and Save waits for a read, so
    /// fields that never loaded can't be saved over it.
    var configurationUnreadable = false
    /// Reads the configuration again: the Notice's Try Again, and a quiet retry when the section shows.
    var tryReading: (@MainActor () -> Void)?
    /// What leaving Settings would lose, for Settings to ask first: set while the token endpoint can't be saved.
    var unsavedProblem: Binding<String?>?

    static let unsavedEndpointProblem = "The token endpoint isn't an https:// address, so the agent's changes "
        + "since it was typed won't be saved."

    static let typeFreelyTitle = "Let the agent type freely"
    static let typeFreelyHelp =
        "The agent can type and run commands in the terminal without asking. It still asks before closing or ending anything."

    @State private var agentID = ""
    @State private var tokenEndpoint = ""
    @State private var appSecret = ""
    /// A private agent's token endpoint and app secret show, and save, only while this is on.
    @State private var isPrivate = false
    @State private var voiceEnabled = true
    @State private var hostServerName = ""
    @State private var hasStoredSecret = false
    @State private var hasLoaded = false
    @State private var saveError: String?
    @State private var didSave = false
    /// What the section last saved, so a field left unchanged isn't saved again, and the stored configuration coming
    /// back from that save doesn't reload the fields over what has been typed since.
    @State private var lastSaved: AgentConfiguration?
    /// The save under way: saves run one at a time, each saving the fields as they are when it starts.
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private enum Field: String, Hashable {
        case agentID = "agent-id", tokenEndpoint = "token-endpoint", appSecret = "app-secret"
        case hostServerName = "host-server-name"
    }

    private var endpoint: AgentEndpointInput { AgentEndpointInput(text: tokenEndpoint) }

    private var endpointIsInvalid: Bool { isPrivate && endpoint == .invalid }

    var body: some View {
        if let actions {
            Section {
                if configurationUnreadable {
                    VoiceMuxNotice(
                        severity: .error,
                        systemImage: "person.badge.key",
                        title: AgentSetUpHint.unreadableTitle,
                        line: AgentSetUpHint.unreadableLine,
                        actions: tryReading.map { retry in
                            [.init(title: ErrorCopy.tryAgain, identifier: "agent.settings.unreadable.retry") {
                                retry()
                            }]
                        } ?? [],
                        identifier: "agent.settings.unreadable"
                    )
                    .noticeListRow()
                }
                if let leadingRow { leadingRow }
                captionedField("Agent ID", placeholder: "Agent ID", field: .agentID)

                Toggle(isOn: savedAtOnce($isPrivate)) {
                    Text("Private agent")
                    Text(VoiceSetupPages.privateAgentNote).voicemuxToggleSubtitle()
                }
                .font(VoiceMuxFont.body)
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("agent.settings.private")

                if isPrivate { privateAgentFields }

                captionedField("Host Server Name", placeholder: "mac-mini", field: .hostServerName)

                Toggle("Voice", isOn: savedAtOnce($voiceEnabled))
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("agent.settings.voice")

                if isPrivate && hasStoredSecret {
                    ConfirmedDestructiveButton(
                        title: "Remove Secret", question: "Remove the app secret?", confirm: "Remove",
                        identifier: "agent.settings.remove-secret"
                    ) { removeSecret(using: actions) }
                }

                if let saveError {
                    Text(saveError)
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(ErrorSeverity.error.text)
                        .accessibilityIdentifier("agent.settings.save-error")
                    Button(ErrorCopy.tryAgain) { saveChanges(using: actions) }
                        .font(VoiceMuxFont.body)
                        .tint(VoiceMuxAccent.fill)
                        .accessibilityIdentifier("agent.settings.save-retry")
                } else if didSave {
                    Text("Saved")
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("agent.settings.saved")
                }

                // Saved with the terminal settings, unlike the switches above; it applies to the conversation on
                // too.
                if let typesFreely {
                    Toggle(isOn: typesFreely) {
                        Text(Self.typeFreelyTitle)
                        Text(Self.typeFreelyHelp).voicemuxToggleSubtitle()
                    }
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("agent.settings.type-freely")
                }
                AgentMemorySettingsRows()
                AgentCheckInSettingsRow()
            } header: {
                VoiceMuxSectionHeader("Agent")
            } footer: {
                if isPrivate {
                    Text(
                        "VoiceMux asks your token endpoint for a short-lived token each time a conversation starts. "
                            + "Conversations never use the ElevenLabs API key."
                    )
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
            }
            .homeListRowSurface()
            .onAppear { if configurationUnreadable { tryReading?() } }
            .task {
                guard !hasLoaded else { return }
                hasLoaded = true
                if let configuration = actions.configuration() { load(configuration) }
                hasStoredSecret = await actions.hasStoredSecret()
                // A secret saved without an endpoint still shows, so it can be removed.
                if hasStoredSecret { isPrivate = true }
            }
            .onChange(of: storedConfiguration) { _, stored in
                // The section's own save coming back leaves the fields as they are: one may have been typed in since.
                guard hasLoaded, let stored, stored != lastSaved else { return }
                load(stored)
                Task { hasStoredSecret = await actions.hasStoredSecret() }
            }
            // A field saves when it is left, Return included; one left as Settings closes saves then.
            .onChange(of: focusedField) { previous, _ in
                if previous != nil { saveChanges(using: actions) }
            }
            .onDisappear { saveChanges(using: actions) }
            .onChange(of: endpointIsInvalid, initial: true) { _, isInvalid in
                unsavedProblem?.wrappedValue = isInvalid ? Self.unsavedEndpointProblem : nil
            }

            ElevenLabsSettingsSection(access: .shared, agentID: storedConfiguration?.agentID)
        }
    }

    private func load(_ configuration: AgentConfiguration) {
        agentID = configuration.agentID
        tokenEndpoint = configuration.tokenEndpoint?.absoluteString ?? ""
        isPrivate = configuration.tokenEndpoint != nil
        voiceEnabled = configuration.voiceEnabled
        hostServerName = configuration.hostServerName ?? ""
    }

    @ViewBuilder private var privateAgentFields: some View {
        captionedField("Token Endpoint", placeholder: "https://", field: .tokenEndpoint)
        captionedField("App Secret", placeholder: hasStoredSecret ? "Saved" : "Not set", field: .appSecret)
    }

    /// One of the Agent's fields, as every Settings field is drawn: its caption above, a clear button while it is
    /// focused, a problem in red under it. A tap anywhere in the row focuses it.
    private func captionedField(_ title: String, placeholder: String, field: Field) -> some View {
        let isEndpoint = field == .tokenEndpoint
        return ConnectionTextInputRow(
            title: title, placeholder: placeholder, text: text(for: field), focus: $focusedField, field: field,
            validationMessage: isEndpoint && endpointIsInvalid ? "Use an https:// address." : nil,
            keyboardType: isEndpoint ? .URL : .default,
            // iOS offers to save a SecureField as a password, but not a one-time code.
            textContentType: isEndpoint ? .URL : field == .appSecret ? .oneTimeCode : nil,
            submitLabel: .done, isSecure: field == .appSecret,
            accessibilityIdentifier: "agent.settings.\(field.rawValue)",
            onSubmit: { focusedField = nil }
        )
    }

    private func text(for field: Field) -> Binding<String> {
        switch field {
        case .agentID: edited($agentID)
        case .tokenEndpoint: edited($tokenEndpoint)
        case .appSecret: edited($appSecret)
        case .hostServerName: edited($hostServerName)
        }
    }

    /// A binding that also clears the "Saved" confirmation, since the field no longer matches what was saved.
    private func edited<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: {
                binding.wrappedValue = $0
                didSave = false
            }
        )
    }

    /// A switch's binding: it clears "Saved" as a field's does, then saves at once.
    private func savedAtOnce(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { binding.wrappedValue },
            set: {
                binding.wrappedValue = $0
                didSave = false
                if let actions { saveChanges(using: actions) }
            }
        )
    }

    private var shownConfiguration: AgentConfiguration {
        AgentConfiguration(
            agentID: agentID.trimmingCharacters(in: .whitespacesAndNewlines),
            tokenEndpoint: isPrivate ? endpoint.url : nil,
            voiceEnabled: voiceEnabled,
            hostServerName: AgentConfiguration.hostServerName(hostServerName)
        )
    }

    /// Saves the fields after any save still under way. Nothing is saved while the endpoint can't be, or while the
    /// stored configuration couldn't be read, so fields that never loaded don't replace it.
    private func saveChanges(using actions: AgentSettingsActions) {
        guard hasLoaded else { return }
        let previous = saveTask
        saveTask = Task {
            await previous?.value
            await saveIfChanged(using: actions)
        }
    }

    /// Saves what the fields hold when it differs from what was saved, or a typed secret. An empty secret field keeps
    /// the stored secret: only Remove Secret clears it.
    private func saveIfChanged(using actions: AgentSettingsActions) async {
        guard !endpointIsInvalid, !configurationUnreadable else { return }
        let configuration = shownConfiguration
        let secret = appSecret
        let saved = lastSaved ?? storedConfiguration
            ?? AgentConfiguration(agentID: "", tokenEndpoint: nil, voiceEnabled: true)
        guard configuration != saved || !secret.isEmpty else { return }
        saveError = nil
        do {
            try await actions.save(configuration, secret.isEmpty ? .keep : .set(secret))
            lastSaved = configuration
            if !secret.isEmpty {
                hasStoredSecret = true
                if appSecret == secret { appSecret = "" }
            }
            didSave = true
        } catch {
            didSave = false
            saveError = error.localizedDescription
            VoiceMuxLog.error(.agent, "agent.settings.saveFailed", error: error)
        }
    }

    /// Removes the stored secret only. Field edits not yet saved stay as they are, unsaved.
    private func removeSecret(using actions: AgentSettingsActions) {
        saveError = nil
        Task {
            do {
                try await actions.removeSecret()
                hasStoredSecret = false
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

#if DEBUG
/// What the Developer section needs from the app to flip the SDK widget on and off.
struct AgentDeveloperActions {
    var isEnabled: @MainActor () -> Bool
    var setEnabled: @MainActor (Bool) async -> Void
}

private struct AgentDeveloperActionsKey: EnvironmentKey {
    static let defaultValue: AgentDeveloperActions? = nil
}

extension EnvironmentValues {
    var agentDeveloperActions: AgentDeveloperActions? {
        get { self[AgentDeveloperActionsKey.self] }
        set { self[AgentDeveloperActionsKey.self] = newValue }
    }
}

/// The Settings "Developer" section, which exists only in DEBUG builds.
struct AgentDeveloperSection: View {
    @Environment(\.agentDeveloperActions) private var actions
    @State private var isOn = false
    @State private var hasLoaded = false

    var body: some View {
        if let actions {
            Section {
                Toggle("Use SDK widget (reference)", isOn: Binding(
                    get: { isOn },
                    set: { newValue in
                        isOn = newValue
                        Task { await actions.setEnabled(newValue) }
                    }
                ))
                .font(VoiceMuxFont.body)
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("agent.debug.widget")
            } header: {
                VoiceMuxSectionHeader("Developer")
            } footer: {
                Text("Overlays the ElevenLabs SDK widget wired to VoiceMux's tools, to compare with the VoiceMux agent UI. Remembered until you turn it off.")
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
            .task {
                guard !hasLoaded else { return }
                hasLoaded = true
                isOn = actions.isEnabled()
            }
        }
    }
}
#endif

extension View {
    /// What the agent's settings sections act through: Settings shows the Agent section only with these.
    #if DEBUG
    func agentSettingsEnvironment(_ actions: AgentSettingsActions, developer: AgentDeveloperActions) -> some View {
        environment(\.agentSettingsActions, actions)
            .environment(\.agentDeveloperActions, developer)
    }
    #else
    func agentSettingsEnvironment(_ actions: AgentSettingsActions, developer: Void) -> some View {
        environment(\.agentSettingsActions, actions)
    }
    #endif
}
