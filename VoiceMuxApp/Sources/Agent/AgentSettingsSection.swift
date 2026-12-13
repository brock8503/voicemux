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

                Toggle(isOn: edited($isPrivate)) {
                    Text("Private agent")
                    Text(VoiceSetupPages.privateAgentNote).voicemuxToggleSubtitle()
                }
                .font(VoiceMuxFont.body)
                .tint(VoiceMuxAccent.fill)
                .accessibilityIdentifier("agent.settings.private")

                if isPrivate { privateAgentFields }

                captionedField("Host Server Name", placeholder: "mac-mini", field: .hostServerName)

                Toggle("Voice", isOn: edited($voiceEnabled))
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("agent.settings.voice")

                if isPrivate && hasStoredSecret {
                    ConfirmedDestructiveButton(
                        title: "Remove Secret", question: "Remove the app secret?", confirm: "Remove",
                        identifier: "agent.settings.remove-secret"
                    ) { removeSecret(using: actions) }
                }

                // It rewrites the agent in ElevenLabs, so it stays a Save of its own (the page's one primary).
                VoiceMuxPrimaryRowButton(title: "Save", identifier: "agent.settings.save") {
                    save(using: actions, secret: appSecret.isEmpty ? .keep : .set(appSecret))
                }
                .disabled(endpointIsInvalid || configurationUnreadable)

                if let saveError {
                    Text(saveError)
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(ErrorSeverity.error.text)
                } else if didSave {
                    Text("Saved")
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("agent.settings.saved")
                }

                // Saved as it changes, unlike the fields above; it applies to the conversation on too.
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
                guard hasLoaded, let stored else { return }
                load(stored)
                Task { hasStoredSecret = await actions.hasStoredSecret() }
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

    private func save(using actions: AgentSettingsActions, secret: AgentSecretEdit) {
        let configuration = AgentConfiguration(
            agentID: agentID.trimmingCharacters(in: .whitespacesAndNewlines),
            tokenEndpoint: isPrivate ? endpoint.url : nil,
            voiceEnabled: voiceEnabled,
            hostServerName: AgentConfiguration.hostServerName(hostServerName)
        )
        saveError = nil
        didSave = false
        Task {
            do {
                try await actions.save(configuration, secret)
                switch secret {
                case .set: hasStoredSecret = true
                case .clear: hasStoredSecret = false
                case .keep: break
                }
                appSecret = ""
                didSave = true
            } catch {
                saveError = error.localizedDescription
            }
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
