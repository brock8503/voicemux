import SwiftUI

/// What Settings needs from the app to read and save the agent's configuration.
struct AgentSettingsActions: Sendable {
    var configuration: @MainActor @Sendable () -> AgentConfiguration?
    var hasStoredSecret: @MainActor @Sendable () async -> Bool
    var save: @MainActor @Sendable (AgentConfiguration, AgentSecretEdit) async throws -> Void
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

/// The Settings "Agent" section: which agent to talk to and where to get its token.
struct AgentSettingsSection: View {
    @Environment(\.agentSettingsActions) private var actions

    @State private var agentID = ""
    @State private var tokenEndpoint = ""
    @State private var appSecret = ""
    @State private var voiceEnabled = true
    @State private var hasStoredSecret = false
    @State private var hasLoaded = false
    @State private var saveError: String?
    @State private var didSave = false

    private var endpoint: AgentEndpointInput { AgentEndpointInput(text: tokenEndpoint) }

    private var endpointIsInvalid: Bool { endpoint == .invalid }

    var body: some View {
        if let actions {
            Section {
                TextField("Agent ID", text: edited($agentID))
                    .font(RemuxFont.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("agent.settings.agent-id")

                VStack(alignment: .leading, spacing: 6) {
                    TextField("Token endpoint", text: edited($tokenEndpoint))
                        .font(RemuxFont.body)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("agent.settings.token-endpoint")
                    if endpointIsInvalid {
                        Text("Use an https:// address.")
                            .font(RemuxFont.font(.footnote))
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("agent.settings.token-endpoint.error")
                    }
                }

                SecureField(hasStoredSecret ? "Saved" : "App secret", text: edited($appSecret))
                    .font(RemuxFont.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("agent.settings.app-secret")

                Toggle("Voice", isOn: edited($voiceEnabled))
                    .font(RemuxFont.body)
                    .tint(.accentColor)
                    .accessibilityIdentifier("agent.settings.voice")

                if hasStoredSecret {
                    Button("Remove secret", role: .destructive) {
                        save(using: actions, secret: .clear)
                    }
                    .font(RemuxFont.body)
                    .accessibilityIdentifier("agent.settings.remove-secret")
                }

                Button("Save") {
                    save(using: actions, secret: appSecret.isEmpty ? .keep : .set(appSecret))
                }
                    .font(RemuxFont.body)
                    .disabled(endpointIsInvalid)
                    .accessibilityIdentifier("agent.settings.save")

                if let saveError {
                    Text(saveError)
                        .font(RemuxFont.font(.footnote))
                        .foregroundStyle(.red)
                } else if didSave {
                    Text("Saved")
                        .font(RemuxFont.font(.footnote))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("agent.settings.saved")
                }
            } header: {
                Text("Agent").font(RemuxFont.body)
            } footer: {
                Text(
                    "Remux asks your token endpoint for a short-lived token each time a conversation starts. "
                        + "Your ElevenLabs API key stays on your server."
                )
                .font(RemuxFont.font(.footnote))
            }
            .libraryHomeListRowSurface()
            .task {
                guard !hasLoaded else { return }
                hasLoaded = true
                if let configuration = actions.configuration() {
                    agentID = configuration.agentID
                    tokenEndpoint = configuration.tokenEndpoint?.absoluteString ?? ""
                    voiceEnabled = configuration.voiceEnabled
                }
                hasStoredSecret = await actions.hasStoredSecret()
            }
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
            tokenEndpoint: endpoint.url,
            voiceEnabled: voiceEnabled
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
}
