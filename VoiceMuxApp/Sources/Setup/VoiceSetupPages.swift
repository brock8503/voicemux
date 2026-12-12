import SwiftUI

/// The Voice step's pages: one checklist in the full wizard, three pages in the focused one. Each is a Form, as
/// Settings is, drawn from the app's own controls: a section per step, its fields as Settings' are, and links and
/// actions as Settings' row buttons.
@MainActor enum VoiceSetupPages {
    static let signUpURL = URL(string: "https://elevenlabs.io/app/sign-up")!
    static let agentsURL = URL(string: "https://elevenlabs.io/app/agents")!
    static let apiKeysURL = URL(string: "https://elevenlabs.io/app/settings/api-keys")!
    /// Most agents are public, and a private one needs a server of the user's own, so the switch says when it applies.
    static let privateAgentNote = "Only for an agent with authentication on in ElevenLabs: its Security tab, "
        + "“Enable authentication”. Needs a token server you host; most people leave this off."
    static let tokenEndpointNote = "Your server's https address. VoiceMux sends it the agent ID and gets back a "
        + "short-lived conversation token."

    static func page(step: VoiceSetupStep, index: Int, mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        let saveThen = { (then: @escaping () -> Void) in
            Task { if await step.saveConfiguration() { then() } }
        }
        if mode == .full {
            return SetupPage(
                identifier: "setup.page.voice.checklist",
                content: AnyView(VoiceChecklistPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Continue", isEnabled: step.canSave, isBusy: step.isSaving) {
                    saveThen(actions.finishStep)
                },
                secondary: SetupButton(title: "Skip voice") { actions.skipStep() },
                scrollsItself: true
            )
        }
        switch index {
        case 0:
            return SetupPage(
                identifier: "setup.page.voice.agent",
                content: AnyView(VoiceAgentPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Next: paste the ID") { actions.next() },
                scrollsItself: true
            )
        case 1:
            return SetupPage(
                identifier: "setup.page.voice.agentID",
                content: AnyView(VoiceAgentIDPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Next: test call", isEnabled: step.canSave, isBusy: step.isSaving) {
                    saveThen(actions.next)
                },
                scrollsItself: true
            )
        default:
            return SetupPage(
                identifier: "setup.page.voice.tools",
                content: AnyView(VoiceToolsPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Done") { actions.finishStep() },
                scrollsItself: true
            )
        }
    }
}

/// The page's text fields, for focus: the checklist's Return in the Agent ID moves on to the API key.
private enum VoiceField: Hashable {
    case agentID, tokenEndpoint, appSecret, apiKey
}

// MARK: Pages

private struct VoiceChecklistPage: View {
    let step: VoiceSetupStep
    @FocusState private var focused: VoiceField?

    var body: some View {
        VoiceSetupForm(
            systemImage: "waveform",
            title: "Voice with ElevenLabs",
            subtitle: "Talk to an agent that can read and drive your terminal. Optional."
        ) {
            Section {
                VoiceSetupLink("Sign Up at ElevenLabs", VoiceSetupPages.signUpURL, id: "signup")
            } header: {
                VoiceStepHeader(number: 1, title: "Create a free account", done: step.isRowDone(1))
            }
            .homeListRowSurface()
            Section {
                VoiceSetupLink("Open Your Agents", VoiceSetupPages.agentsURL, id: "agents")
            } header: {
                VoiceStepHeader(number: 2, title: "Create an agent, then copy its ID", done: step.isRowDone(2))
            }
            .homeListRowSurface()
            VoiceAgentIDSection(
                step: step, focus: $focused, header: VoiceStepHeader(
                    number: 3, title: "Paste the Agent ID", done: step.isRowDone(3)
                ),
                returnGoesToKey: true
            )
            VoiceSyncSections(step: step, focus: $focused, number: 4, rowID: 4)
            VoiceCallSection(step: step, call: step.call, number: 5, rowID: 5)
        }
    }
}

private struct VoiceAgentPage: View {
    let step: VoiceSetupStep

    var body: some View {
        VoiceSetupForm(
            systemImage: "person.crop.circle.badge.plus",
            title: "Create your agent",
            subtitle: "A free ElevenLabs account and an agent are all voice needs."
        ) {
            Section {
                VoiceSetupLink("Sign Up at ElevenLabs", VoiceSetupPages.signUpURL, id: "signup")
            } header: {
                VoiceStepHeader(number: 1, title: "Create a free account", done: step.isRowDone(1))
            }
            .homeListRowSurface()
            Section {
                VoiceSetupLink("Open Your Agents", VoiceSetupPages.agentsURL, id: "agents")
            } header: {
                VoiceStepHeader(number: 2, title: "Create an agent", done: step.isRowDone(2))
            } footer: {
                VoiceSetupNote("Give it any name. You'll copy its ID next.")
            }
            .homeListRowSurface()
        }
    }
}

private struct VoiceAgentIDPage: View {
    let step: VoiceSetupStep
    @FocusState private var focused: VoiceField?

    var body: some View {
        VoiceSetupForm(
            systemImage: "doc.on.clipboard",
            title: "Paste your Agent ID",
            subtitle: "In ElevenLabs, open your agent. The ID is under its name, starting agent_."
        ) {
            Section {
                VoiceAgentIDLookAlike()
                VoiceSetupLink("Open Your Agents", VoiceSetupPages.agentsURL, id: "agents")
            } header: {
                VoiceMuxSectionHeader("Where to find it")
            }
            .homeListRowSurface()
            VoiceAgentIDSection(
                step: step, focus: $focused, header: VoiceMuxSectionHeader("Agent"),
                note: "Pasted from the clipboard automatically when you come back."
            )
        }
    }
}

private struct VoiceToolsPage: View {
    let step: VoiceSetupStep
    @FocusState private var focused: VoiceField?

    var body: some View {
        VoiceSetupForm(
            systemImage: "wrench.and.screwdriver",
            title: "Give it its tools, then say hello",
            subtitle: "Both are optional, and you can come back to them from Settings."
        ) {
            VoiceSyncSections(step: step, focus: $focused, number: 1, rowID: 4)
            VoiceCallSection(step: step, call: step.call, number: 2, rowID: 5)
        }
    }
}

// MARK: Sections

/// The Agent ID, and a private agent's token endpoint and app secret behind a switch.
private struct VoiceAgentIDSection<Header: View>: View {
    @Bindable var step: VoiceSetupStep
    let focus: FocusState<VoiceField?>.Binding
    let header: Header
    var note: String?
    /// On the checklist, Return moves on to the API key field.
    var returnGoesToKey = false

    var body: some View {
        Section {
            ConnectionTextInputRow(
                title: "Agent ID", placeholder: "agent_…", text: $step.agentIDText, focus: focus, field: .agentID,
                validationMessage: nil, submitLabel: returnGoesToKey ? .next : .done,
                note: step.agentID == nil ? nil : .init(text: "That's an Agent ID."),
                accessibilityIdentifier: "setup.voice.agentID",
                onSubmit: { if returnGoesToKey { focus.wrappedValue = .apiKey } }
            )
            Toggle(isOn: $step.showsPrivateAgent) {
                Text("Private agent")
                Text(VoiceSetupPages.privateAgentNote).font(VoiceMuxFont.footnote)
            }
            .font(VoiceMuxFont.body)
            .tint(VoiceMuxAccent.fill)
            .accessibilityIdentifier("setup.voice.private")
            if step.showsPrivateAgent {
                ConnectionTextInputRow(
                    title: "Token Endpoint", placeholder: "https://", text: $step.tokenEndpointText, focus: focus,
                    field: .tokenEndpoint,
                    validationMessage: step.endpoint == .invalid
                        ? "The token endpoint must be an https address." : nil,
                    keyboardType: .URL,
                    note: step.endpoint == .invalid ? nil : .init(text: VoiceSetupPages.tokenEndpointNote),
                    accessibilityIdentifier: "setup.voice.tokenEndpoint",
                    onSubmit: { focus.wrappedValue = .appSecret }
                )
                ConnectionTextInputRow(
                    title: "App Secret", placeholder: "App secret, if it has one", text: $step.appSecretText,
                    focus: focus, field: .appSecret, validationMessage: nil, submitLabel: .done, isSecure: true,
                    accessibilityIdentifier: "setup.voice.appSecret", onSubmit: {}
                )
            }
        } header: {
            header
        } footer: {
            if let error = step.saveError {
                VoiceSetupError(error).accessibilityIdentifier("setup.voice.saveError")
            } else if let note {
                VoiceSetupNote(note)
            }
        }
        .homeListRowSurface()
    }
}

/// The API key, used once to give the agent VoiceMux's tools, and then the plan to apply.
private struct VoiceSyncSections: View {
    @Bindable var step: VoiceSetupStep
    let focus: FocusState<VoiceField?>.Binding
    let number: Int
    let rowID: Int

    var body: some View {
        Section {
            VoiceSetupLink("Get an API Key", VoiceSetupPages.apiKeysURL, id: "apiKeys")
            ConnectionTextInputRow(
                title: "API Key", placeholder: "API key", text: $step.apiKey, focus: focus, field: .apiKey,
                validationMessage: nil, submitLabel: .done, isSecure: true,
                accessibilityIdentifier: "setup.voice.apiKey", onSubmit: {}
            )
            switch step.syncState {
            case .planned, .applying:
                EmptyView()
            default:
                VoiceRowAction(
                    "Give the Agent Its Tools", isBusy: step.syncState == .planning, id: "setup.voice.sync"
                ) {
                    step.planSync()
                }
                .disabled(!step.canPlanSync)
            }
        } header: {
            VoiceStepHeader(number: number, title: "Give the agent its tools", done: step.isRowDone(4), rowID: rowID)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                VoiceSetupNote(
                    "An API key, used once to give the agent VoiceMux's tools; not kept. "
                        + (step.fullControl
                            ? "Full control is on, so the tmux tool goes too."
                            : "Full control is off. It would add a tmux tool that can run any tmux command.")
                )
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

        switch step.syncState {
        case .planned(let plan):
            VoiceSyncPlanSection(step: step, plan: plan, isApplying: false)
        case .applying(let plan):
            VoiceSyncPlanSection(step: step, plan: plan, isApplying: true)
        default:
            EmptyView()
        }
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
private struct VoiceSyncPlanSection: View {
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
            }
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

private struct VoiceCallSection: View {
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
