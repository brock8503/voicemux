import SwiftUI

/// Settings' "ElevenLabs" section, after Agent: the API key VoiceMux keeps to edit the agent and give it its tools,
/// and the Agent Prompt page it opens.
/// The key is kept only once the user taps Save Key, and Remove Key forgets it after a confirmation.
struct ElevenLabsSettingsSection: View {
    static let footer =
        "Kept in this iPhone's keychain only: not synced, not backed up, never logged. Used to edit the agent and "
        + "give it its tools; conversations don't need it. Create a key restricted to ElevenLabs Agents, Write."
    static let removeTitle = "Remove the API key?"
    static let removeMessage =
        "VoiceMux forgets the key. The agent keeps its prompt and tools, and conversations still start. To edit the "
        + "agent or update its tools again, enter a key."

    var access: ElevenLabsAccess
    /// The saved Agent ID, which the Agent Prompt page edits.
    var agentID: String?

    @State private var hasKey: Bool?
    @State private var key = ""
    @State private var isConfirmingRemove = false
    @State private var error: String?
    @FocusState private var isKeyFocused: Bool

    var body: some View {
        Section {
            if hasKey == true {
                LabeledContent("API Key") {
                    Text("Saved on this iPhone")
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                .font(VoiceMuxFont.body)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("elevenlabs.settings.key.saved")
            } else if hasKey == false {
                keyField
                Button("Save Key") { save() }
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .disabled(ElevenLabsKey.trimmed(key) == nil)
                    .accessibilityIdentifier("elevenlabs.settings.key.save")
            }

            promptRow

            if hasKey == true {
                Button("Remove Key", role: .destructive) { isConfirmingRemove = true }
                    .font(VoiceMuxFont.body)
                    .accessibilityIdentifier("elevenlabs.settings.key.remove")
                    .confirmationDialog(Self.removeTitle, isPresented: $isConfirmingRemove, titleVisibility: .visible) {
                        Button("Remove Key", role: .destructive) { remove() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(Self.removeMessage)
                    }
            }

            if let error {
                Text(error)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(ErrorSeverity.error.text)
                    .accessibilityIdentifier("elevenlabs.settings.key.error")
            }
        } header: {
            VoiceMuxSectionHeader("ElevenLabs")
        } footer: {
            Text(Self.footer)
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
        .task { await refresh() }
    }

    /// The Agent Prompt page, once there is a key and an Agent ID; until then the row says which is missing.
    private var promptRow: some View {
        let agentID = self.agentID.flatMap { ElevenLabsToolSync.isValidID($0) ? $0 : nil }
        let missing = hasKey != true ? "Needs a key" : agentID == nil ? "Needs an Agent ID" : nil
        return NavigationLink {
            if let agentID { ElevenLabsPromptEditor(agentID: agentID, access: access) }
        } label: {
            Label {
                LabeledContent("Agent Prompt") {
                    if let missing {
                        Text(missing)
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                }
            } icon: {
                Image(systemName: "text.bubble")
                    .foregroundStyle(VoiceMuxAccent.fill)
            }
        }
        .font(VoiceMuxFont.body)
        .disabled(missing != nil)
        .accessibilityIdentifier("elevenlabs.settings.prompt")
    }

    /// The key field under its caption; a tap anywhere in the row focuses it, as in the Agent section.
    private var keyField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("API Key")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityHidden(true)
            SecureField("Not set", text: $key, prompt: VoiceMuxAppPalette.placeholderText("Not set"))
                .focused($isKeyFocused)
                // iOS offers to save a SecureField as a password, but not a one-time code.
                .textContentType(.oneTimeCode)
                .font(VoiceMuxFont.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { save() }
                .accessibilityLabel("ElevenLabs API Key")
                .accessibilityIdentifier("elevenlabs.settings.key")
        }
        .contentShape(Rectangle())
        .onTapGesture { isKeyFocused = true }
    }

    private func refresh() async {
        do {
            hasKey = try await access.keyStore.apiKey() != nil
        } catch {
            hasKey = false
            VoiceMuxLog.error(.agent, "elevenlabs.key.readFailed", error: error)
        }
    }

    private func save() {
        guard ElevenLabsKey.trimmed(key) != nil else { return }
        let typed = key
        error = nil
        Task {
            do {
                try await access.keyStore.saveAPIKey(typed)
                key = ""
                hasKey = true
            } catch {
                self.error = "The key couldn't be saved: \(error.localizedDescription)"
                VoiceMuxLog.error(.agent, "elevenlabs.key.saveFailed", error: error)
            }
        }
    }

    private func remove() {
        error = nil
        Task {
            do {
                try await access.keyStore.removeAPIKey()
                hasKey = false
            } catch {
                self.error = "The key couldn't be removed: \(error.localizedDescription)"
                VoiceMuxLog.error(.agent, "elevenlabs.key.removeFailed", error: error)
            }
        }
    }
}
