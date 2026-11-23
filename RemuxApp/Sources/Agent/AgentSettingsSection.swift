import SwiftUI

/// What Settings needs from the app to read and save the agent's configuration.
struct AgentSettingsActions: Sendable {
    var configuration: @MainActor @Sendable () -> AgentConfiguration?
    var storedSecret: @MainActor @Sendable () async -> String?
    var save: @MainActor @Sendable (AgentConfiguration, String?) async throws -> Void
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
    @State private var storedSecret: String?
    @State private var hasLoaded = false
    @State private var saveError: String?
    @State private var didSave = false

    /// The token provider rejects anything but https, so Settings does too.
    private var endpointURL: URL? {
        let trimmed = tokenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    private var endpointIsInvalid: Bool {
        let trimmed = tokenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let url = endpointURL, url.scheme?.lowercased() == "https", url.host?.isEmpty == false else {
            return true
        }
        return false
    }

    var body: some View {
        if let actions {
            Section {
                TextField("Agent ID", text: $agentID)
                    .font(RemuxFont.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("agent.settings.agent-id")

                VStack(alignment: .leading, spacing: 6) {
                    TextField("Token endpoint", text: $tokenEndpoint)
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

                SecureField(hasStoredSecret ? "Saved" : "App secret", text: $appSecret)
                    .font(RemuxFont.body)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("agent.settings.app-secret")

                Toggle("Voice", isOn: $voiceEnabled)
                    .font(RemuxFont.body)
                    .tint(.accentColor)
                    .accessibilityIdentifier("agent.settings.voice")

                Button("Save") { save(using: actions) }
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
                storedSecret = await actions.storedSecret()
                hasStoredSecret = storedSecret != nil
            }
        }
    }

    private func save(using actions: AgentSettingsActions) {
        let configuration = AgentConfiguration(
            agentID: agentID.trimmingCharacters(in: .whitespacesAndNewlines),
            tokenEndpoint: endpointURL,
            voiceEnabled: voiceEnabled
        )
        // An empty field keeps the stored secret; saving a nil secret would delete it.
        let secret = appSecret.isEmpty ? storedSecret : appSecret
        saveError = nil
        didSave = false
        Task {
            do {
                try await actions.save(configuration, secret)
                storedSecret = secret
                hasStoredSecret = secret != nil
                appSecret = ""
                didSave = true
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}
