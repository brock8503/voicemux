import SwiftUI

// The Voice step's pages' parts (VoiceSetupPages.swift): their Form, step headers, badges, row actions,
// links and notes.

/// A Form page opening with its heading, as setup's look and server pages do.
struct VoiceSetupForm<Content: View>: View {
    let systemImage: String
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            Section {
                // In line with the section headers under it, as on setup's other Form pages.
                SetupPageHeading(systemImage: systemImage, title: title, subtitle: subtitle)
                    .padding(.horizontal, 16)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            content
        }
        .libraryHomeGroupedScrollBackground()
    }
}

/// A step's section header: its number and title, and a Done badge once it is done.
struct VoiceStepHeader: View {
    let number: Int
    let title: String
    let done: Bool
    /// The checklist's row number, for its identifier, when it differs from the number shown.
    var rowID: Int?

    var body: some View {
        HStack(spacing: 8) {
            VoiceMuxSectionHeader("\(number). \(title)")
            if done { VoiceSetupBadge("Done") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number): \(title)")
        .accessibilityValue(done ? "done" : "todo")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("setup.voice.row.\(rowID ?? number)")
    }
}

/// Settings' badge: caption semibold in an accent capsule.
struct VoiceSetupBadge: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.font(.caption, weight: .semibold))
            .foregroundStyle(.primary)
            .textCase(nil)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(VoiceMuxAccent.selectedFill, in: Capsule())
    }
}

/// A Settings row action: a Form button in the accent, with a spinner after it while it works.
struct VoiceRowAction: View {
    let title: String
    var isBusy = false
    let id: String
    let action: () -> Void

    init(_ title: String, isBusy: Bool = false, id: String, action: @escaping () -> Void) {
        self.title = title
        self.isBusy = isBusy
        self.id = id
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                Spacer(minLength: 0)
                if isBusy { ProgressView() }
            }
        }
        .font(VoiceMuxFont.body)
        .tint(VoiceMuxAccent.fill)
        .accessibilityIdentifier(id)
    }
}

/// A row that opens ElevenLabs: a Settings row action with the outward arrow.
struct VoiceSetupLink: View {
    let title: String
    let url: URL
    let id: String

    init(_ title: String, _ url: URL, id: String) {
        self.title = title
        self.url = url
        self.id = id
    }

    var body: some View {
        Link(destination: url) {
            Label(title, systemImage: "arrow.up.right")
        }
        .font(VoiceMuxFont.body)
        .tint(VoiceMuxAccent.fill)
        .accessibilityIdentifier("setup.voice.link.\(id)")
    }
}

/// A drawing of where ElevenLabs shows the ID, in the code box's look. Static, with no real ID.
struct VoiceAgentIDLookAlike: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ElevenLabs › Agents › VoiceMux")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            HStack(spacing: 6) {
                Text("agent_01jx…4k2f")
                    .font(.system(.callout, design: .monospaced))
                Image(systemName: "doc.on.doc")
                    .font(VoiceMuxFont.footnote)
                Text("copy this")
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(VoiceMuxAccent.fill)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Where the ID is: under the agent's name, with a copy button")
    }
}

/// A section's note: footnote in the section header's colour.
struct VoiceSetupNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
    }
}

/// A problem, as Settings shows one: footnote in red.
struct VoiceSetupError: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(VoiceMuxFont.footnote)
            .foregroundStyle(ErrorSeverity.error.text)
    }
}

/// Watches the app go and come back for the clipboard and the key, and ends the call and drops the key when the
/// page goes.
struct VoiceSetupLifecycle: ViewModifier {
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

extension View {
    func voiceSetupLifecycle(_ step: VoiceSetupStep) -> some View {
        modifier(VoiceSetupLifecycle(step: step))
    }
}

/// The row that unfolds a private agent's switch and fields: most agents are public, so they start folded away.
struct VoicePrivateAgentFold: View {
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                Text("Private agent (advanced)")
                    .font(VoiceMuxFont.body)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOpen ? "Shown" : "Hidden")
        .accessibilityIdentifier("setup.voice.private.more")
    }
}
