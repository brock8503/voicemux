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

/// The field while dictation runs: the draft as it was and the settled words in the text colour, then the words
/// still changing in the accent with a dotted underline. It shows the newest lines, up to three, and no caret;
/// it takes no touches, as the draft can't be edited until dictation ends.
struct GhosttyComposerLiveDictationField: View {
    static let maximumLines: CGFloat = 3

    let live: GhosttyComposerLiveDictation
    let changingColor: Color
    let placeholder: String
    let identifier: String

    var body: some View {
        content
            .font(VoiceMuxFont.terminalInput)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(maxHeight: maximumHeight, alignment: .bottom)
            .clipped()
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

    /// Three lines of the field's font, and the room above and below them.
    private var maximumHeight: CGFloat {
        ceil(VoiceMuxFont.uiTerminalInput.lineHeight * Self.maximumLines) + 10
    }
}

/// What sits where the + and the composer's row are while dictation runs: a red dot and "Dictating" while it
/// listens, and the phase's message while it starts or finishes.
struct GhosttyComposerDictationLabel: View {
    let phase: GhosttyComposerDictationPhase
    let identifier: String

    var body: some View {
        HStack(spacing: 6) {
            if phase == .recording {
                Circle()
                    .fill(Color(uiColor: .systemRed))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(VoiceMuxFont.caption.weight(.semibold))
                .foregroundStyle(GhosttyPhoneChromePalette.chromeSecondaryForeground)
                .lineLimit(1)
        }
        .padding(.leading, 12)
        .frame(height: GhosttyComposeBar.controlSide)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var title: String {
        switch phase.composerStatus {
        case .message(let message): message
        case .none, .meter: "Dictating"
        }
    }
}

/// A ring around the Stop button that swells with the voice: the bar's level meter, folded into the button.
struct GhosttyComposerDictationLevelRing: View {
    @ObservedObject var model: GhosttyComposerAudioLevelModel
    let color: Color

    var body: some View {
        let level = min(1, max(0, model.levels.last ?? 0))
        Circle()
            .strokeBorder(color, lineWidth: 1.5 + (level * 3))
            .frame(width: 40, height: 40)
            .animation(.easeOut(duration: 0.08), value: level)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
