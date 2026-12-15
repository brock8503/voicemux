import SwiftUI
import UIKit

/// Settings' Agent Prompt page: the ElevenLabs agent's system prompt and first message, saved to the agent as the
/// page is left. While there is an edit, Back saves it first and stays for a conflict or an error, and Revert takes
/// the edit back. Back during a conflict asks: Save Mine Anyway, Discard (the edit to the clipboard) or Keep Editing.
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
    static let leaveConflictNote =
        "The agent was changed in ElevenLabs after you opened it. Discarding copies your prompt to the clipboard first."

    @State private var model: ElevenLabsPromptEditorModel
    @FocusState private var focused: Field?
    @State private var isAskingToLeave = false
    /// Set when the way out was a pull on the Settings sheet, so leaving closes Settings, not just this page.
    @State private var leavesSettings = false
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsPageLeaving.self) private var settingsLeaving: SettingsPageLeaving?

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
        // Settings' sheet, when it is one, stays up for a pull while the page has something to save: the pull is
        // handed to Settings, which leaves this page as Back does.
        .holdingSheet(model.isEdited || model.isSaving) { leave(closingSettings: true) }
        .toolbar { toolbar }
        .alert("Your Edit Isn't Saved", isPresented: $isAskingToLeave) {
            Button("Save Mine Anyway", role: .destructive) {
                Task {
                    await model.save(overwrite: true)
                    if model.saveState == .saved { left() }
                }
            }
            .accessibilityIdentifier("elevenlabs.prompt.leave.overwrite")
            Button("Discard") {
                model.discardForLeaving()
                left()
            }
            .accessibilityIdentifier("elevenlabs.prompt.leave.discard")
            Button("Keep Editing", role: .cancel) {}
                .accessibilityIdentifier("elevenlabs.prompt.leave.keepEditing")
        } message: {
            Text(Self.leaveConflictNote)
        }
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
                ElevenLabsPromptEditorStatus(model: model, leave: left)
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
            ToolbarItem(placement: .topBarLeading) {
                if model.isSaving {
                    ProgressView()
                        .accessibilityIdentifier("elevenlabs.prompt.saving")
                } else {
                    Button { leave() } label: {
                        Image(systemName: "chevron.backward")
                    }
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("elevenlabs.prompt.back")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Revert") { model.revert() }
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("elevenlabs.prompt.revert")
            }
        }
    }

    /// Back with an edit: saves it and closes, stays for an error, and asks during a conflict.
    private func leave(closingSettings: Bool = false) {
        leavesSettings = closingSettings
        if case .conflict = model.saveState {
            isAskingToLeave = true
            return
        }
        Task {
            if await model.saveForLeaving() { left() }
        }
    }

    /// Off the page: back to Settings, or Settings closed when the way out was a pull on its sheet.
    private func left() {
        if leavesSettings, let close = settingsLeaving?.closeSettings { close() } else { dismiss() }
    }
}

/// The note above the fields: saving, saved, a failed save with Try Again, or a conflict with its two ways out.
private struct ElevenLabsPromptEditorStatus: View {
    let model: ElevenLabsPromptEditorModel
    /// Off the page, as Back leaves it.
    let leave: () -> Void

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
                Button("Leave Without Saving", role: .destructive) {
                    model.discardForLeaving()
                    leave()
                }
                .font(VoiceMuxFont.body)
                .accessibilityIdentifier("elevenlabs.prompt.leaveWithoutSaving")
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
