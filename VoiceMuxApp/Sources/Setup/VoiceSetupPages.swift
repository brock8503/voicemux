import SwiftUI

/// The Voice step's pages: one checklist in the full wizard, three pages in the focused one.
@MainActor enum VoiceSetupPages {
    static let signUpURL = URL(string: "https://elevenlabs.io/app/sign-up")!
    static let agentsURL = URL(string: "https://elevenlabs.io/app/agents")!
    static let apiKeysURL = URL(string: "https://elevenlabs.io/app/settings/api-keys")!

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
                secondary: SetupButton(title: "Skip voice") { actions.skipStep() }
            )
        }
        switch index {
        case 0:
            return SetupPage(
                identifier: "setup.page.voice.agent",
                content: AnyView(VoiceAgentPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Next: paste the ID") { actions.next() }
            )
        case 1:
            return SetupPage(
                identifier: "setup.page.voice.agentID",
                content: AnyView(VoiceAgentIDPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Next: test call", isEnabled: step.canSave, isBusy: step.isSaving) {
                    saveThen(actions.next)
                }
            )
        default:
            return SetupPage(
                identifier: "setup.page.voice.tools",
                content: AnyView(VoiceToolsPage(step: step).voiceSetupLifecycle(step)),
                primary: SetupButton(title: "Done") { actions.finishStep() }
            )
        }
    }
}

// MARK: Pages

private struct VoiceChecklistPage: View {
    @Bindable var step: VoiceSetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupPageHeading(
                systemImage: "waveform",
                title: "Voice with ElevenLabs",
                subtitle: "Talk to an agent that can read and drive your terminal. Optional."
            )
            VoiceSetupCard {
                VoiceSetupRow(number: 1, done: step.isRowDone(1), title: "Create a free account") {
                    VoiceSetupLink("elevenlabs.io/app/sign-up", VoiceSetupPages.signUpURL, id: "signup")
                }
                VoiceSetupRow(number: 2, done: step.isRowDone(2), title: "Create an agent, then copy its ID") {
                    VoiceSetupLink("elevenlabs.io/app/agents", VoiceSetupPages.agentsURL, id: "agents")
                }
                VoiceSetupRow(number: 3, done: step.isRowDone(3), title: "Paste the Agent ID") {
                    VoiceAgentIDFields(step: step, showsFound: false, returnGoesToKey: true)
                }
                VoiceSetupRow(
                    number: 4, done: step.isRowDone(4),
                    title: "An API key, used once to give the agent VoiceMux's tools; not kept"
                ) {
                    VoiceSyncControls(step: step)
                }
                VoiceSetupRow(number: 5, done: step.isRowDone(5), title: "Say hello: a test call", isLast: true) {
                    VoiceCallControls(step: step, call: step.call)
                }
            }
        }
    }
}

private struct VoiceAgentPage: View {
    let step: VoiceSetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupPageHeading(
                systemImage: "person.crop.circle.badge.plus",
                title: "Create your agent",
                subtitle: "A free ElevenLabs account and an agent are all voice needs."
            )
            VoiceSetupCard {
                VoiceSetupRow(number: 1, done: step.isRowDone(1), title: "Create a free account") {
                    VoiceSetupLink("elevenlabs.io/app/sign-up", VoiceSetupPages.signUpURL, id: "signup")
                }
                VoiceSetupRow(number: 2, done: step.isRowDone(2), title: "Create an agent", isLast: true) {
                    VoiceSetupLink("elevenlabs.io/app/agents", VoiceSetupPages.agentsURL, id: "agents")
                }
            }
            VoiceSetupNote("Give it any name. You'll copy its ID next.")
        }
    }
}

private struct VoiceAgentIDPage: View {
    let step: VoiceSetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupPageHeading(
                systemImage: "doc.on.clipboard",
                title: "Paste your Agent ID",
                subtitle: "In ElevenLabs, open your agent. The ID is under its name, starting agent_."
            )
            VoiceAgentIDLookAlike()
            VoiceSetupLink("Open your agents in ElevenLabs ↗", VoiceSetupPages.agentsURL, id: "agents")
            VoiceAgentIDFields(step: step, showsFound: true)
            VoiceSetupNote("Pasted from the clipboard automatically when you come back.")
        }
    }
}

private struct VoiceToolsPage: View {
    let step: VoiceSetupStep

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            SetupPageHeading(
                systemImage: "wrench.and.screwdriver",
                title: "Give it its tools, then say hello",
                subtitle: "Both are optional, and you can come back to them from Settings."
            )
            VoiceSetupCard {
                VoiceSetupRow(
                    number: 1, done: step.isRowDone(4),
                    title: "An API key, used once to give the agent VoiceMux's tools; not kept", rowID: 4
                ) {
                    VoiceSyncControls(step: step)
                }
                VoiceSetupRow(
                    number: 2, done: step.isRowDone(5), title: "Say hello: a test call", isLast: true, rowID: 5
                ) {
                    VoiceCallControls(step: step, call: step.call)
                }
            }
        }
    }
}

// MARK: Rows

private struct VoiceAgentIDFields: View {
    @Bindable var step: VoiceSetupStep
    let showsFound: Bool
    /// On the checklist, Return moves on to the API key field.
    var returnGoesToKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Agent ID", text: $step.agentIDText, prompt: VoiceMuxAppPalette.placeholderText("agent_…"))
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(returnGoesToKey ? .next : .done)
                    .onSubmit { if returnGoesToKey { step.wantsAPIKeyFocus = true } }
                    .accessibilityLabel("Agent ID")
                    .accessibilityIdentifier("setup.voice.agentID")
                if step.agentID != nil {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        if showsFound { Text("found") }
                    }
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(showsFound ? "✓ found" : "Valid")
                    .accessibilityIdentifier("setup.voice.agentID.found")
                }
                PasteButton(payloadType: String.self) { strings in
                    let pasted = strings.first.flatMap(VoiceSetupClipboard.agentID(in:))
                    Task { @MainActor in
                        if let pasted { step.agentIDText = pasted }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("setup.voice.paste")
            }
            .padding(10)
            .background(VoiceMuxAppPalette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            DisclosureGroup("Private agent? Use a token endpoint", isExpanded: $step.showsPrivateAgent) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Token Endpoint", text: $step.tokenEndpointText,
                              prompt: VoiceMuxAppPalette.placeholderText("https://"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("setup.voice.tokenEndpoint")
                    if step.endpoint == .invalid {
                        Text("The token endpoint must be an https address.")
                            .font(VoiceMuxFont.font(.footnote))
                            .foregroundStyle(.red)
                    }
                    SecureField("App Secret", text: $step.appSecretText,
                                prompt: VoiceMuxAppPalette.placeholderText("App secret, if it has one"))
                        .accessibilityIdentifier("setup.voice.appSecret")
                }
                .padding(.top, 6)
            }
            .font(VoiceMuxFont.font(.footnote))
            .accessibilityIdentifier("setup.voice.private")

            if let error = step.saveError {
                Text(error)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("setup.voice.saveError")
            }
        }
    }
}

private struct VoiceSyncControls: View {
    @Bindable var step: VoiceSetupStep
    @FocusState private var keyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VoiceSetupLink("elevenlabs.io/app/settings/api-keys", VoiceSetupPages.apiKeysURL, id: "apiKeys")
            SecureField("API key", text: $step.apiKey, prompt: VoiceMuxAppPalette.placeholderText("API key"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($keyFocused)
                .submitLabel(.done)
                .padding(10)
                .background(VoiceMuxAppPalette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("setup.voice.apiKey")
                .onChange(of: step.wantsAPIKeyFocus) { _, wants in
                    guard wants else { return }
                    keyFocused = true
                    step.wantsAPIKeyFocus = false
                }
            Text(step.fullControl
                 ? "Full control is on, so the tmux tool goes too."
                 : "Full control is off. It would add a tmux tool that can run any tmux command.")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("setup.voice.fullControl")

            switch step.syncState {
            case .planned(let plan):
                VoiceSyncPlanView(step: step, plan: plan, isApplying: false)
            case .applying(let plan):
                VoiceSyncPlanView(step: step, plan: plan, isApplying: true)
            default:
                Button {
                    step.planSync()
                } label: {
                    HStack(spacing: 8) {
                        Text("Give the agent its tools")
                        if step.syncState == .planning { ProgressView() }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!step.canPlanSync)
                .accessibilityIdentifier("setup.voice.sync")
            }

            if let result = Self.result(step.syncState) {
                Text(result)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(Self.isFailure(step.syncState) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .accessibilityIdentifier("setup.voice.syncResult")
            }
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
private struct VoiceSyncPlanView: View {
    let step: VoiceSetupStep
    let plan: ElevenLabsToolSync.Plan
    let isApplying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("For the agent “\(plan.agentName ?? "unnamed")”:")
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
            if plan.isInSync {
                Text("Its tools are already up to date. Nothing will change.")
                    .font(VoiceMuxFont.font(.footnote))
            }
            ForEach(Self.lines(plan), id: \.0) { title, names in
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    Text(names.joined(separator: ", "))
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 12) {
                Button {
                    step.applySync()
                } label: {
                    HStack(spacing: 8) {
                        Text("Apply")
                        if isApplying { ProgressView() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isApplying)
                .accessibilityIdentifier("setup.voice.applySync")
                Button("Cancel") { step.cancelSync() }
                    .disabled(isApplying)
                    .accessibilityIdentifier("setup.voice.cancelSync")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VoiceMuxAppPalette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup.voice.syncPlan")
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

private struct VoiceCallControls: View {
    let step: VoiceSetupStep
    let call: VoiceSetupCall

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if call.isOnCall {
                    Button("Hang up", role: .destructive) { call.hangUp() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("setup.voice.hangUp")
                } else {
                    Button("Call") { step.startCall() }
                        .buttonStyle(.bordered)
                        .disabled(!step.canSave)
                        .accessibilityIdentifier("setup.voice.call")
                }
            }
            if let status = Self.status(call) {
                Text(status)
                    .font(VoiceMuxFont.font(.footnote))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("setup.voice.callStatus")
            }
        }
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

// MARK: Parts

/// A drawing of where ElevenLabs shows the ID. Static, with no real ID.
private struct VoiceAgentIDLookAlike: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ElevenLabs › Agents › VoiceMux")
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text("agent_01jx…4k2f")
                    .font(.system(.subheadline, design: .monospaced))
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                Text("copy this")
                    .font(VoiceMuxFont.font(.caption, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VoiceMuxAppPalette.homeRowSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Where the ID is: under the agent's name, with a copy button")
    }
}

private struct VoiceSetupCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(VoiceMuxAppPalette.homeRowSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A numbered row with its status circle: the number while to do, a check once done.
private struct VoiceSetupRow<Detail: View>: View {
    let number: Int
    let done: Bool
    let title: String
    var isLast = false
    /// The checklist's row number, for its identifier, when it differs from the number shown.
    var rowID: Int?
    @ViewBuilder let detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    Circle().fill(
                        done ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(VoiceMuxAppPalette.rowIconSurface)
                    )
                    if done {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(number)").font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    }
                }
                .frame(width: 26, height: 26)
                .accessibilityElement()
                .accessibilityLabel("Step \(number)")
                .accessibilityValue(done ? "done" : "todo")
                .accessibilityIdentifier("setup.voice.row.\(rowID ?? number)")
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(VoiceMuxFont.font(.body))
                    detail
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            if !isLast { Divider().padding(.leading, 54) }
        }
    }
}

private struct VoiceSetupLink: View {
    let title: String
    let url: URL
    let id: String

    init(_ title: String, _ url: URL, id: String) {
        self.title = title
        self.url = url
        self.id = id
    }

    var body: some View {
        Link(title, destination: url)
            .font(VoiceMuxFont.font(.footnote, weight: .semibold))
            .foregroundStyle(VoiceMuxAccent.fill)
            .accessibilityIdentifier("setup.voice.link.\(id)")
    }
}

private struct VoiceSetupNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.font(.footnote))
            .foregroundStyle(.secondary)
    }
}

/// Watches the app go and come back for the clipboard and the key, and ends the call and drops the key when the
/// page goes.
private struct VoiceSetupLifecycle: ViewModifier {
    let step: VoiceSetupStep
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: step.appLeft()
                case .active: step.appReturned()
                default: break
                }
            }
            .onDisappear { step.pagesGone() }
    }
}

private extension View {
    func voiceSetupLifecycle(_ step: VoiceSetupStep) -> some View {
        modifier(VoiceSetupLifecycle(step: step))
    }
}
