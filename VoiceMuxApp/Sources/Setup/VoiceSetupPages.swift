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
    /// How to make the agent: any will do, as long as it stays public, so it needs no token server.
    /// Under the checklist, beside Skip voice: skipping isn't for good.
    static let skipNote = "Skipping? Set voice up later in Settings › Voice."
    static let createAgentNote = "Any name and voice. Leave Security › authentication off."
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
enum VoiceField: Hashable {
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
            } footer: {
                VoiceSetupNote(VoiceSetupPages.createAgentNote)
            }
            .homeListRowSurface()
            VoiceAgentIDSection(
                step: step, focus: $focused, header: VoiceStepHeader(
                    number: 3, title: "Paste the Agent ID", done: step.isRowDone(3)
                ),
                returnGoesToKey: true
            )
            // The call first: it needs no API key, and shows the agent works before the key is asked for.
            VoiceCallSection(step: step, call: step.call, number: 4, rowID: 5)
            VoiceSyncSections(step: step, focus: $focused, number: 5, rowID: 4, isOptional: true)
            Section {} footer: {
                VoiceSetupNote(VoiceSetupPages.skipNote)
            }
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
                VoiceSetupNote(VoiceSetupPages.createAgentNote + " You'll copy its ID next.")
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
            title: "Say hello, then add its tools",
            subtitle: "Both are optional, and you can come back to them from Settings."
        ) {
            VoiceCallSection(step: step, call: step.call, number: 1, rowID: 5)
            VoiceSyncSections(step: step, focus: $focused, number: 2, rowID: 4)
        }
    }
}

// MARK: Sections

/// The Agent ID, and a private agent's token endpoint and app secret behind a switch, which is folded away under a
/// row of its own: most agents are public. It starts unfolded when the switch is already on.
private struct VoiceAgentIDSection<Header: View>: View {
    @Bindable var step: VoiceSetupStep
    let focus: FocusState<VoiceField?>.Binding
    let header: Header
    var note: String?
    /// On the checklist, Return moves on to the API key field.
    var returnGoesToKey = false
    @State private var showsPrivateRow: Bool?

    private var isPrivateRowOpen: Bool { showsPrivateRow ?? step.showsPrivateAgent }

    var body: some View {
        Section {
            ConnectionTextInputRow(
                title: "Agent ID", placeholder: "agent_…", text: $step.agentIDText, focus: focus, field: .agentID,
                validationMessage: nil, submitLabel: returnGoesToKey ? .next : .done,
                note: step.agentID == nil ? nil : .init(text: "That's an Agent ID."),
                accessibilityIdentifier: "setup.voice.agentID",
                onSubmit: { if returnGoesToKey { focus.wrappedValue = .apiKey } }
            )
            VoicePrivateAgentFold(isOpen: isPrivateRowOpen) {
                withAnimation { showsPrivateRow = !isPrivateRowOpen }
            }
            if isPrivateRowOpen {
                privateAgentRows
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

    @ViewBuilder private var privateAgentRows: some View {
        Toggle(isOn: $step.showsPrivateAgent) {
            Text("Private agent")
            Text(VoiceSetupPages.privateAgentNote).voicemuxToggleSubtitle()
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
                focus: focus, field: .appSecret, validationMessage: nil, textContentType: .oneTimeCode,
                submitLabel: .done, isSecure: true,
                accessibilityIdentifier: "setup.voice.appSecret", onSubmit: {}
            )
        }
    }
}
