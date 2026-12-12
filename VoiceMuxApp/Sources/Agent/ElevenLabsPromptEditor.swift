import SwiftUI
import UIKit

/// Settings' Agent Prompt page: the ElevenLabs agent's system prompt and first message, saved to the agent. While
/// there is an edit, Revert stands where Back was, so the page can't be left with the edit unsaved and unnoticed.
/// Below them, what VoiceMux itself tells every conversation, which is not saved to the agent.
struct ElevenLabsPromptEditor: View {
    static let alsoSentFooter =
        "Sent at the start of every conversation, after the prompt, with your recent conversations when Remember "
        + "conversations is on. Not saved to the agent."
    static let firstMessageFooter = "Said when a conversation starts. Empty, the agent waits for you to speak. "
        + "Let Check-ins Speak First keeps it as this iPhone's greeting, so a check-in after silence can open instead."
    static let checkInOpeningFooter = "VoiceMux fills {{remux_opening}}: a check-in's words after silence, else the "
        + "greeting kept on this iPhone. Other apps using this agent need to send remux_opening too."
    static let savedNote = "Saved. The agent uses it from the next conversation."
    static let conflictNote =
        "The agent was changed in ElevenLabs after you opened it. Saving now would replace that change."

    @State private var model: ElevenLabsPromptEditorModel
    @FocusState private var focused: Field?

    private enum Field: Hashable { case prompt, firstMessage }
    private static let statusID = "status"

    init(agentID: String, access: ElevenLabsAccess) {
        _model = State(initialValue: ElevenLabsPromptEditorModel(
            agentID: agentID, access: access, copy: { UIPasteboard.general.string = $0 }
        ))
    }

    var body: some View {
        ScrollViewReader { reader in
            form
                // The note about a save sits above the fields: bring it into view, the keyboard gone, as it changes.
                .onChange(of: model.saveState) { _, state in
                    guard state != .idle else { return }
                    focused = nil
                    withAnimation { reader.scrollTo(Self.statusID, anchor: .top) }
                }
        }
        .navigationTitle("Agent Prompt")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.isEdited || model.isSaving)
        .toolbar { toolbar }
        .task {
            guard model.loaded == nil else { return }
            await model.load()
        }
    }

    private var form: some View {
        Form {
            switch model.phase {
            case .loading:
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading the agent…")
                            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    }
                    .font(VoiceMuxFont.body)
                    .accessibilityIdentifier("elevenlabs.prompt.loading")
                }
                .homeListRowSurface()
            case .loadFailed(let message):
                Section {
                    Text(message)
                        .font(VoiceMuxFont.font(.footnote))
                        .foregroundStyle(ErrorSeverity.error.text)
                        .accessibilityIdentifier("elevenlabs.prompt.loadError")
                    Button("Try Again") { Task { await model.load() } }
                        .font(VoiceMuxFont.body)
                        .tint(VoiceMuxAccent.fill)
                        .accessibilityIdentifier("elevenlabs.prompt.reload")
                }
                .homeListRowSurface()
            case .ready:
                ElevenLabsPromptEditorStatus(model: model)
                    .id(Self.statusID)
                fields
            }
        }
        .voicemuxAppGroupedScrollBackground()
    }

    @ViewBuilder private var fields: some View {
        Section {
            TextEditor(text: $model.prompt)
                .font(VoiceMuxFont.font(.subheadline))
                .frame(minHeight: 250)
                .scrollContentBackground(.hidden)
                .disabled(model.isSaving)
                .focused($focused, equals: .prompt)
                .accessibilityLabel("System Prompt")
                .accessibilityIdentifier("elevenlabs.prompt.text")
        } header: {
            VoiceMuxSectionHeader("System Prompt")
        } footer: {
            Text(promptFooter)
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()

        Section {
            TextField("First message", text: $model.firstMessage, axis: .vertical)
                .font(VoiceMuxFont.body)
                .disabled(model.isSaving)
                .focused($focused, equals: .firstMessage)
                .accessibilityLabel("First Message")
                .accessibilityIdentifier("elevenlabs.prompt.firstMessage")
            if !model.opensWithCheckIns {
                Button("Let Check-ins Speak First") { model.letCheckInsSpeakFirst() }
                    .font(VoiceMuxFont.body)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("elevenlabs.prompt.checkInOpening")
            }
        } header: {
            VoiceMuxSectionHeader("First Message")
        } footer: {
            Text(model.opensWithCheckIns ? Self.checkInOpeningFooter : Self.firstMessageFooter)
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()

        Section {
            Text(AgentStyleInstruction.text)
                .font(VoiceMuxFont.font(.subheadline))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityIdentifier("elevenlabs.prompt.alsoSent")
        } header: {
            VoiceMuxSectionHeader("Also Sent by VoiceMux")
        } footer: {
            Text(Self.alsoSentFooter)
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
        }
        .homeListRowSurface()
    }

    private var promptFooter: String {
        var parts: [String] = []
        if let name = model.loaded?.name, !name.isEmpty { parts.append("Agent “\(name)”") }
        if let changed = model.loaded?.updatedAt {
            parts.append("changed in ElevenLabs " + changed.formatted(.relative(presentation: .named)))
        }
        let lead = parts.joined(separator: ", ")
        return (lead.isEmpty ? "" : lead + ". ") + "\(model.prompt.count) characters."
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.isEdited || model.isSaving {
            ToolbarItem(placement: .cancellationAction) {
                Button("Revert") { model.revert() }
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("elevenlabs.prompt.revert")
            }
        }
        if model.phase == .ready {
            ToolbarItem(placement: .confirmationAction) {
                if model.isSaving {
                    ProgressView()
                        .accessibilityIdentifier("elevenlabs.prompt.saving")
                } else {
                    Button("Save") { Task { await model.save() } }
                        .fontWeight(.semibold)
                        .disabled(!model.isEdited)
                        .accessibilityIdentifier("elevenlabs.prompt.save")
                }
            }
        }
    }
}

/// The note above the fields: saving, saved, a failed save with Try Again, or a conflict with its two ways out.
private struct ElevenLabsPromptEditorStatus: View {
    let model: ElevenLabsPromptEditorModel

    var body: some View {
        switch model.saveState {
        case .idle:
            EmptyView()
        case .saving:
            note("Saving to ElevenLabs…", id: "elevenlabs.prompt.savingNote")
        case .saved:
            note(ElevenLabsPromptEditor.savedNote, id: "elevenlabs.prompt.saved")
        case .failed(let message):
            Section {
                Text(message)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(ErrorSeverity.error.text)
                    .accessibilityIdentifier("elevenlabs.prompt.saveError")
                Button("Try Again") { Task { await model.save() } }
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("elevenlabs.prompt.retry")
            }
            .homeListRowSurface()
        case .conflict:
            Section {
                Text(ElevenLabsPromptEditor.conflictNote)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(ErrorSeverity.warning.text)
                    .accessibilityIdentifier("elevenlabs.prompt.conflict")
                Button("Load the ElevenLabs Version") { model.loadTheirs() }
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("elevenlabs.prompt.loadTheirs")
                Button("Save Mine Anyway", role: .destructive) { Task { await model.save(overwrite: true) } }
                    .font(VoiceMuxFont.body)
                    .accessibilityIdentifier("elevenlabs.prompt.overwrite")
            } footer: {
                Text("Loading it copies your edit to the clipboard first.")
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
    }

    private func note(_ text: String, id: String) -> some View {
        Section {
            Text(text)
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .accessibilityIdentifier(id)
        }
        .homeListRowSurface()
    }
}
