import Observation
import SwiftUI

/// Step 3, Tour: five cards, each a small live demo of something VoiceMux does, drawn in the terminal's theme. The
/// demos are look-alikes with no session, audio or network behind them.
@Observable @MainActor final class TourSetupStep: SetupStep {
    let id = SetupStepID.tour
    let title = "Tour"
    let settingsRowTitle = "Take the tour…"
    var settingsBadge: String? { nil }
    var canSkip: Bool { true }

    @ObservationIgnored private let context: SetupContext

    init(context: SetupContext) {
        self.context = context
    }

    func pageCount(in mode: SetupMode) -> Int { 1 }

    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(
            identifier: "setup.page.tour.cards",
            content: AnyView(TourSetupPage(context: context)),
            primary: SetupButton(title: "Next") { actions.finishStep() }
        )
    }

    func doneSummary() -> String { "Tour" }
}

enum TourCard: String, CaseIterable, Identifiable {
    case composer, voice, previews, history, agentDots

    var id: String { rawValue }

    /// Its name in the row under the pager.
    var name: String {
        self == .agentDots ? "agent dots" : rawValue
    }

    var title: String {
        switch self {
        case .composer: "The composer"
        case .voice: "Voice"
        case .previews: "Previews"
        case .history: "History"
        case .agentDots: "Agent dots"
        }
    }

    var body: String {
        switch self {
        case .composer:
            "Write with the full iOS keyboard, spelling and dictation, then send to the pane. Empty sends Enter."
        case .voice:
            "Talk to an agent that can read and drive your terminal. Tap the orb to hear how it goes."
        case .previews:
            "Tap a file path or a link in the output, and it opens in a drawer without leaving the terminal."
        case .history:
            "The hist key lists the pane's last commands. Pick one to put it at the prompt."
        case .agentDots:
            "Each window in the menu shows a dot per agent: working, idle, or needing you."
        }
    }

    /// The agent dots card's tap: working, then idle, then needing you, then working again.
    static func nextAgentState(_ state: TerminalPaneAgentState) -> TerminalPaneAgentState {
        switch state {
        case .working: .idle
        case .idle: .needsAttention
        case .needsAttention: .working
        }
    }
}

private struct TourSetupPage: View {
    let context: SetupContext
    @State private var selection = TourCard.composer

    var body: some View {
        SetupLookPage(context: context, title: "What VoiceMux does", subtitle: "Swipe through. Each card is live: try it.") { settings in
            let index = TourCard.allCases.firstIndex(of: selection) ?? 0
            TabView(selection: $selection) {
                ForEach(TourCard.allCases) { card in
                    TourCardView(card: card, settings: settings)
                        .padding(.horizontal, 2)
                        .tag(card)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("setup.tour.card.\(card.rawValue)")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 300)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("setup.tour.pager")
            .accessibilityValue("\(index + 1) of \(TourCard.allCases.count)")

            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(TourCard.allCases) { card in
                        Circle()
                            .fill(card == selection ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(VoiceMuxAppPalette.separator))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityHidden(true)
                SetupChipFlow(spacing: 4) {
                    ForEach(TourCard.allCases) { card in
                        Button(card.name) { selection = card }
                            .font(VoiceMuxFont.footnote)
                            .foregroundStyle(card == selection ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(.secondary))
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("setup.tour.name.\(card.rawValue)")
                        if card != TourCard.allCases.last {
                            Text("·").font(VoiceMuxFont.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// A card: its demo in the terminal's colours, then its title and words.
private struct TourCardView: View {
    let card: TourCard
    let settings: TerminalSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TourTerminal(theme: settings.theme) {
                switch card {
                case .composer: TourComposerDemo(theme: settings.theme)
                case .voice: TourVoiceDemo(theme: settings.theme)
                case .previews: TourPreviewsDemo(theme: settings.theme)
                case .history: TourHistoryDemo(settings: settings)
                case .agentDots: TourAgentDotsDemo()
                }
            }
            .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(VoiceMuxFont.headline)
                Text(card.body)
                    .font(VoiceMuxFont.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(VoiceMuxAppPalette.separator, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// A rounded patch of terminal in `theme`'s colours.
private struct TourTerminal<Content: View>: View {
    let theme: TerminalTheme
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .background(Color(uiColor: theme.terminalBackgroundUIColor))
            .foregroundStyle(TourInk.foreground(theme))
            .font(VoiceMuxFont.fixed(13))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            // A theme whose background is the page's still shows where the terminal is.
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
            }
            .environment(\.colorScheme, theme.terminalBackgroundUIColor.isDarkTourColor ? .dark : .light)
    }
}

private enum TourInk {
    static func foreground(_ theme: TerminalTheme) -> Color {
        Color(uiColor: UIColor(voicemuxHex: theme.terminalForegroundHex))
    }

    static func accent(_ theme: TerminalTheme) -> Color {
        VoiceMuxAccent.color(for: theme)
    }

    /// Animates unless Reduce Motion is on.
    static func change(_ reduceMotion: Bool, _ body: () -> Void) {
        if reduceMotion {
            body()
        } else {
            withAnimation(.easeOut(duration: 0.25), body)
        }
    }
}

private extension UIColor {
    var isDarkTourColor: Bool {
        var white: CGFloat = 0
        getWhite(&white, alpha: nil)
        return white < 0.5
    }
}

private struct TourComposerDemo: View {
    let theme: TerminalTheme
    @State private var lines = ["$ npm test", "✓ 128 passed", "$"]
    @State private var draft = "git commit -m \"fix login\""
    @State private var showsHint = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.suffix(5).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .foregroundStyle(line.hasPrefix("✓") ? theme.paletteColor(2) : TourInk.foreground(theme))
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Text(draft.isEmpty ? "Message" : draft)
                    .font(VoiceMuxFont.subheadline)
                    .foregroundStyle(draft.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsHint {
                    Text("tap ↑ to send")
                        .font(VoiceMuxFont.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.secondary.opacity(0.2), in: Capsule())
                }
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(uiColor: theme.accentInkUIColor))
                        .frame(width: 30, height: 30)
                        .background(TourInk.accent(theme), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("setup.tour.composer.send")
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    /// Sends the draft, or Enter when it is empty, as the composer does.
    private func send() {
        TourInk.change(reduceMotion) {
            if lines.last == "$" { lines.removeLast() }
            if draft.isEmpty {
                lines.append("$")
            } else {
                lines.append("$ \(draft)")
                lines.append("[main 3f2a1c9] fix login")
                lines.append("$")
                draft = ""
            }
            showsHint = false
        }
    }
}

private struct TourVoiceDemo: View {
    let theme: TerminalTheme
    @State private var shown: [String] = []
    @State private var isTalking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let script = ["You: what failed in the last test run?", "Agent: Nothing. 128 passed in 4.2 s."]

    var body: some View {
        VStack(spacing: 12) {
            Button(action: play) {
                AgentOrb(level: isTalking ? 0.5 : 0, activity: isTalking ? .speaking : .listening, diameter: 64, isStill: !isTalking)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agent")
            .accessibilityIdentifier("setup.tour.voice.orb")
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.self) { line in
                    Text(line)
                        .foregroundStyle(line.hasPrefix("Agent") ? TourInk.accent(theme) : TourInk.foreground(theme))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    /// Plays the scripted exchange, a line about every 0.8 s, then stills the orb.
    private func play() {
        guard !isTalking else { return }
        shown = []
        isTalking = true
        Task { @MainActor in
            for line in Self.script {
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 300 : 800))
                TourInk.change(reduceMotion) { shown.append(line) }
            }
            try? await Task.sleep(for: .milliseconds(600))
            isTalking = false
        }
    }
}

private struct TourPreviewsDemo: View {
    let theme: TerminalTheme
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("$ npm run lint")
                    Text("1 problem in")
                    Button { TourInk.change(reduceMotion) { isOpen = true } } label: {
                        Text("src/login.ts").underline().foregroundStyle(TourInk.accent(theme))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("setup.tour.previews.link")
                    Text("  12:5  'token' is never used")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                if isOpen {
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(.secondary).frame(width: 36, height: 4).frame(maxWidth: .infinity)
                        Text("export function login(user: User) {")
                        Text("  const token = sign(user)")
                        Text("  return session(user)")
                    }
                    .font(VoiceMuxFont.fixed(11))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: proxy.size.height / 3 + 30, alignment: .top)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.move(edge: .bottom))
                    .onTapGesture { TourInk.change(reduceMotion) { isOpen = false } }
                    .accessibilityIdentifier("setup.tour.previews.sheet")
                }
            }
        }
    }
}

private struct TourHistoryDemo: View {
    let settings: TerminalSettings
    @State private var isOpen = false
    @State private var prompt = "$"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The commands the sample menu lists, newest first: the one nearest the key is picked.
    private static let newest = "git status"

    private var shown: TerminalSettings {
        var shown = settings
        shown.toolbarKeys = .default
        return shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(prompt)
            Spacer(minLength: 0)
            if isOpen {
                SetupMenuPreview(settings: shown, menu: .sample)
                    .onTapGesture {
                        TourInk.change(reduceMotion) {
                            prompt = "$ \(Self.newest)"
                            isOpen = false
                        }
                    }
            } else {
                SetupToolbarPreview(settings: shown)
                    .onTapGesture { TourInk.change(reduceMotion) { isOpen = true } }
                    .accessibilityAddTraits(.isButton)
            }
        }
        .accessibilityIdentifier("setup.tour.history")
    }
}

private struct TourAgentDotsDemo: View {
    @State private var first = TerminalPaneAgentState.working
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            row(title: "0: editor", panes: "1 pane", dots: nil)
            Button { TourInk.change(reduceMotion) { first = TourCard.nextAgentState(first) } } label: {
                row(title: "1: agents", panes: "3 panes", dots: TerminalNavigationAgentDots([first, .idle, .needsAttention]))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("setup.tour.agentDots.row")
        }
    }

    private func row(title: String, panes: String, dots: TerminalNavigationAgentDots?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(VoiceMuxFont.body)
                Text(panes).font(VoiceMuxFont.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if let dots {
                TerminalNavigationAgentDotsView(dots: dots)
            }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
