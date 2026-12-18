import SwiftUI
import UIKit

/// The draft while dictation runs, split into what has settled and the words the recogniser may still change.
///
/// The controller hands back the whole draft each time it hears more (`GhosttyComposerDictationDraft.merging`:
/// the draft as it was, a space, then everything heard). Neither recogniser says which words are final until
/// the end, so a word counts as settled once two hearings in a row agree on it and on everything before it, and
/// the word being spoken is always still changing. A recogniser that revises an earlier word moves the line back.
struct GhosttyComposerLiveDictation: Equatable {
    /// The draft when dictation started.
    let snapshot: String
    /// The draft as shown: the snapshot, then everything heard so far.
    private(set) var text: String
    /// How many characters at the end of `text` may still change.
    private(set) var changingCount = 0
    private var previousHeard = ""

    init(snapshot: String) {
        self.snapshot = snapshot
        text = snapshot
    }

    var settledText: Substring { text.dropLast(changingCount) }
    var changingText: Substring { text.suffix(changingCount) }
    /// The settled part of what was heard, without the snapshot: what VoiceOver reads.
    var settledHeard: String {
        String(settledText.dropFirst(min(snapshot.count, settledText.count)))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Takes the draft the controller produced from the latest hearing.
    mutating func update(draft: String) {
        let heard = draft.hasPrefix(snapshot) ? Array(draft.dropFirst(snapshot.count)) : Array(draft)
        let agreed = zip(previousHeard, heard).prefix { $0 == $1 }.count
        // Settled up to the end of the last whole word both hearings agree on, with its space when more followed
        // it. When nothing new was heard, the last word may still grow.
        var boundary = agreed
        if agreed < heard.count, heard[agreed].isWhitespace {
            boundary += 1
        } else if agreed == heard.count || agreed == 0 || !heard[agreed - 1].isWhitespace {
            while boundary > 0, !heard[boundary - 1].isWhitespace { boundary -= 1 }
        }
        text = draft
        changingCount = heard.count - boundary
        previousHeard = String(heard)
    }
}

extension GhosttyComposerDictationPhase {
    /// What the live field says before any words are in it: the phase's message while dictation starts or
    /// finishes, "Listening…" while it listens.
    var liveFieldPlaceholder: String {
        if case .message(let message) = composerStatus { return message }
        return "Listening\u{2026}"
    }
}

/// The field while dictation runs: the draft as it was and the settled words in the text colour, then the words
/// still changing in the accent with a dotted underline. It grows a line at a time with what is heard, up to the
/// six lines the typed text stops at, then scrolls inside, always to the newest words; the growth and the
/// scroll ease, or jump with Reduce Motion. No caret, and it takes no touches, as the draft can't be edited until
/// dictation ends.
struct GhosttyComposerLiveDictationField: View {
    private static let end = "end"
    /// The typed field's one idle line and the room above and below it.
    private static let idleHeight: CGFloat = 36
    static let maximumLines: CGFloat = 6

    let live: GhosttyComposerLiveDictation
    let changingColor: Color
    let placeholder: String
    let identifier: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.composerTextCap) private var textCap
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    content
                        .font(VoiceMuxFont.terminalInput)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            withAnimation(motion) { contentHeight = height }
                        }
                    Color.clear.frame(height: 1).id(Self.end)
                }
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: min(max(Self.idleHeight, contentHeight + 1), maximumHeight))
            .onChange(of: live.text) {
                withAnimation(motion) { reader.scrollTo(Self.end, anchor: .bottom) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Dictating")
        .accessibilityValue(live.text)
        .accessibilityIdentifier(identifier)
        .onChange(of: live.settledHeard) { old, new in
            guard UIAccessibility.isVoiceOverRunning, new.hasPrefix(old), new.count > old.count else { return }
            let phrase = new.dropFirst(old.count).trimmingCharacters(in: .whitespaces)
            guard !phrase.isEmpty else { return }
            var announcement = AttributedString(phrase)
            announcement.accessibilitySpeechAnnouncementPriority = .low
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    @ViewBuilder
    private var content: some View {
        if live.text.isEmpty {
            Text(placeholder)
                .foregroundStyle(VoiceMuxAppPalette.placeholder)
        } else {
            Text(attributed)
        }
    }

    private var attributed: AttributedString {
        var settled = AttributedString(live.settledText)
        settled.foregroundColor = Color(uiColor: .label)
        var changing = AttributedString(live.changingText)
        changing.foregroundColor = changingColor
        changing.underlineStyle = Text.LineStyle(pattern: .dot, color: changingColor)
        return settled + changing
    }

    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.35) }

    /// As the typed text: the composer's stop in portrait, else six lines of the field's font and the room above
    /// and below them.
    /// The stops' cap when the bar has them. Live words don't report growth; the stop moves once they reach the field.
    private var maximumHeight: CGFloat {
        textCap ?? ceil(VoiceMuxFont.uiTerminalInput.lineHeight * Self.maximumLines) + 10
    }
}
