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
    private var model: VoiceMuxRootModel
    @State private var selection = TourCard.composer
    /// Compact in landscape on a phone: the cards turn sideways and shorter, so a whole card shows above Next.
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isShort: Bool { verticalSizeClass == .compact }

    init(context: SetupContext) {
        self.context = context
        model = context.model
    }

    var body: some View {
        let settings = model.setupShownSettings
        let index = TourCard.allCases.firstIndex(of: selection) ?? 0
        VStack(alignment: .leading, spacing: 16) {
            // In landscape the line under the title goes too, so the whole card and its dots fit above Next.
            SetupPageHeading(
                systemImage: "sparkles", title: "What VoiceMux does",
                subtitle: isShort ? nil : "Swipe through. Each card is live: try it."
            )
            TabView(selection: $selection) {
                ForEach(TourCard.allCases) { card in
                    TourCardView(card: card, settings: settings, isSideways: isShort)
                        .padding(.horizontal, 2)
                        .tag(card)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("setup.tour.card.\(card.rawValue)")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: isShort ? 150 : 300)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("setup.tour.pager")
            .accessibilityValue("\(index + 1) of \(TourCard.allCases.count)")
            VoiceMuxPageDots(count: TourCard.allCases.count, current: index)
                .frame(maxWidth: .infinity)
        }
    }
}

/// A card: its demo in the terminal's colours, then its title and words; sideways, the words beside the demo.
private struct TourCardView: View {
    let card: TourCard
    let settings: TerminalSettings
    var isSideways = false

    var body: some View {
        let layout = isSideways
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 10))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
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
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
