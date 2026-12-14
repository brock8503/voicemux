import SwiftUI

/// The API key, used to give the agent VoiceMux's tools, and then the plan to apply.
struct VoiceSyncSections: View {
    @Bindable var step: VoiceSetupStep
    let focus: FocusState<VoiceField?>.Binding
    let number: Int
    let rowID: Int
    /// Says so in its header, on the checklist, where Continue doesn't wait for it.
    var isOptional = false

    var body: some View {
        Section {
            VoiceSetupLink("Get an API Key", VoiceSetupPages.apiKeysURL, id: "apiKeys")
            ConnectionTextInputRow(
                title: "API Key", placeholder: step.hasSavedKey ? "Saved on this iPhone" : "API key",
                text: $step.apiKey, focus: focus, field: .apiKey,
                validationMessage: nil, textContentType: .oneTimeCode, submitLabel: .done, isSecure: true,
                note: .init(text: Self.keyNote(hasSavedKey: step.hasSavedKey)),
                accessibilityIdentifier: "setup.voice.apiKey", onSubmit: {}
            )
            if !step.hasSavedKey {
                Toggle(Self.rememberTitle, isOn: $step.remembersKey)
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("setup.voice.rememberKey")
            }
            switch step.syncState {
            case .planned, .applying:
                EmptyView()
            default:
                VoiceRowAction(
                    Self.syncTitle(hasKey: step.hasKey), isBusy: step.syncState == .planning,
                    id: "setup.voice.sync"
                ) {
                    step.planSync()
                }
                .disabled(!step.canPlanSync)
            }
        } header: {
            VoiceStepHeader(
                number: number, title: "Let the agent see and use your terminal" + (isOptional ? " · Optional" : ""),
                done: step.isRowDone(4), rowID: rowID
            )
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                VoiceSetupNote(Self.toolsNote)
                VoiceSetupNote(Self.fullControlNote(isOn: step.fullControl))
                    .accessibilityIdentifier("setup.voice.fullControl")
                if let result = Self.result(step.syncState) {
                    Group {
                        if Self.isFailure(step.syncState) { VoiceSetupError(result) } else { VoiceSetupNote(result) }
                    }
                    .accessibilityIdentifier("setup.voice.syncResult")
                }
            }
        }
        .homeListRowSurface()
        // Settings may have saved or removed a key since the step was made.
        .task { await step.refreshSavedKey() }

        planSection
    }

    @ViewBuilder private var planSection: some View {
        switch step.syncState {
        case .planned(let plan):
            VoiceSyncPlanSection(step: step, plan: plan, isApplying: false)
        case .applying(let plan):
            VoiceSyncPlanSection(step: step, plan: plan, isApplying: true)
        default:
            EmptyView()
        }
    }

    /// What the tools are for: without them the agent can only talk.
    static let toolsNote = "Adds VoiceMux's tools (read a pane, type, switch sessions…) to your agent in ElevenLabs, "
        + "with an API key that has Agents write access. Without them the agent can talk, but can't see or touch "
        + "your terminal."
    /// Under the key field: what the key is for and whether it is kept, or, with one kept, that it is used.
    static func keyNote(hasSavedKey: Bool) -> String {
        hasSavedKey
            ? "Using the key saved on this iPhone."
            : "Used to give the agent VoiceMux's tools. Kept on this iPhone only if you turn on Remember this key."
    }

    static let rememberTitle = "Remember this key"

    static func fullControlNote(isOn: Bool) -> String {
        isOn
            ? "Full control is on, so the tool that runs any tmux command goes too."
            : "Full control is off, so the tool that runs any tmux command is left out."
    }

    /// The sync button's title: what it does once there's a key, and what it waits for before.
    static func syncTitle(hasKey: Bool) -> String {
        hasKey ? "Add VoiceMux's Tools" : "Paste an API Key First"
    }

    static func result(_ state: VoiceSetupStep.SyncState) -> String? {
        switch state {
        case .synced(let report):
            let parts = [
                (report.created, "created"), (report.updated, "updated"),
                (report.attached, "attached"), (report.detached, "detached"),
            ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            return parts.isEmpty
                ? "The agent's tools were already up to date."
                : "The agent has its tools: " + parts.joined(separator: ", ") + "."
        case .failed(let message):
            return message
        case .idle, .planning, .planned, .applying:
            return nil
        }
    }

    static func isFailure(_ state: VoiceSetupStep.SyncState) -> Bool {
        if case .failed = state { return true }
        return false
    }
}

/// What the sync will write, by tool name, before anything is: condition (a) of the Voice plan's approval.
struct VoiceSyncPlanSection: View {
    let step: VoiceSetupStep
    let plan: ElevenLabsToolSync.Plan
    let isApplying: Bool

    var body: some View {
        Section {
            Text("For the agent “\(plan.agentName ?? "unnamed")”:")
                .font(VoiceMuxFont.font(.body, weight: .semibold))
                .accessibilityIdentifier("setup.voice.syncPlan")
            if plan.isInSync {
                Text("Its tools are already up to date. Nothing will change.")
                    .font(VoiceMuxFont.body)
            } else if let summary = Self.summary(plan) {
                Text(summary)
                    .font(VoiceMuxFont.body)
                    .accessibilityIdentifier("setup.voice.syncPlan.summary")
            }
            // The tools by name, for whoever wants them: a long list of identifiers to most people.
            if !Self.lines(plan).isEmpty {
                DisclosureGroup("Show Tools") { toolLines }
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
            }
            VoiceRowAction("Apply", isBusy: isApplying, id: "setup.voice.applySync") { step.applySync() }
                .fontWeight(.semibold)
                .disabled(isApplying)
            VoiceRowAction("Cancel", id: "setup.voice.cancelSync") { step.cancelSync() }
                .disabled(isApplying)
        } header: {
            VoiceMuxSectionHeader("Changes")
        } footer: {
            VoiceSetupNote("Nothing is written until you apply.")
        }
        .homeListRowSurface()
    }

    private var toolLines: some View {
        ForEach(Self.lines(plan), id: \.0) { title, names in
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                Text(names.joined(separator: ", "))
                    .font(.system(.footnote, design: .monospaced))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("setup.voice.syncPlan.line")
        }
    }

    static let liveTranscriptsLine = "Turns on live transcripts, so your words show as you speak."

    /// The plan's counts, then the live transcripts it turns on; nil when it changes neither.
    static func summary(_ plan: ElevenLabsToolSync.Plan) -> String? {
        let counts = summary(
            added: plan.create.count + plan.adopt.count + plan.attach.count,
            updated: plan.update.count, detached: plan.detach.count
        )
        let live = plan.clientEvents == nil ? nil : liveTranscriptsLine
        let parts = [counts, live].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The plan in a line, as "Adds 23 tools, updates 1.", nil when it changes nothing it counts.
    static func summary(added: Int, updated: Int, detached: Int) -> String? {
        let parts = [("adds", added), ("updates", updated), ("detaches", detached)]
            .filter { $0.1 > 0 }
            .enumerated()
            .map { index, part in "\(part.0) \(part.1)" + (index == 0 ? (part.1 == 1 ? " tool" : " tools") : "") }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: ", ") + "."
    }

    static func lines(_ plan: ElevenLabsToolSync.Plan) -> [(String, [String])] {
        [
            ("Create", plan.create),
            ("Update", plan.update),
            ("Adopt: in your workspace, overwritten and attached", plan.adopt),
            ("Attach: in your workspace, as they are", plan.attach),
            ("Detach: no longer VoiceMux's; kept in your workspace", plan.detach),
            ("Remove old copies stored on the agent", plan.dropInline),
        ].filter { !$0.1.isEmpty }
    }
}

struct VoiceCallSection: View {
    let step: VoiceSetupStep
    let call: VoiceSetupCall
    let number: Int
    let rowID: Int

    var body: some View {
        Section {
            if call.isOnCall {
                Button("Hang Up", role: .destructive) { call.hangUp() }
                    .font(VoiceMuxFont.body)
                    .accessibilityIdentifier("setup.voice.hangUp")
            } else {
                VoiceRowAction("Call", id: "setup.voice.call") { step.startCall() }
                    .disabled(!step.canSave)
            }
        } header: {
            VoiceStepHeader(number: number, title: "Say hello: a test call", done: step.isRowDone(5), rowID: rowID)
        } footer: {
            if let status = Self.status(call) {
                if case .failed = call.state, !call.heard {
                    VoiceSetupError(status).accessibilityIdentifier("setup.voice.callStatus")
                } else {
                    VoiceSetupNote(status).accessibilityIdentifier("setup.voice.callStatus")
                }
            }
        }
        .homeListRowSurface()
    }

    static func status(_ call: VoiceSetupCall) -> String? {
        if call.heard { return "Heard: the agent answered" }
        switch call.state {
        case .idle: return nil
        case .connecting: return "Connecting…"
        case .live: return "Live: say hello"
        case .failed(let message): return message
        case .ended: return "Ended before the agent spoke"
        }
    }
}
