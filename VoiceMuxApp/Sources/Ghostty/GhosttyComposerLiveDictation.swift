import SwiftUI
import UIKit

/// The words dictation added since the user last edited, split into what has settled and the words the
/// recogniser may still change.
///
/// `GhosttyComposerDictationSpot` hands it those words each time the recogniser hears more. Neither recogniser
/// says which words are final until the end, so a word counts as settled once two hearings in a row agree on it
/// and on everything before it, and the word being spoken is always still changing. A recogniser that revises an
/// earlier word moves the line back.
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

/// VoiceOver reads the dictated words as they settle, at low priority, so typing and speech don't talk over
/// each other.
private struct DictatedWordsAnnouncement: ViewModifier {
    let settled: String?

    func body(content: Content) -> some View {
        content.onChange(of: settled) { old, new in
            guard UIAccessibility.isVoiceOverRunning, let new, new.count > (old ?? "").count else { return }
            let phrase = new.hasPrefix(old ?? "") ? String(new.dropFirst((old ?? "").count)) : new
            let trimmed = phrase.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            var announcement = AttributedString(trimmed)
            announcement.accessibilitySpeechAnnouncementPriority = .low
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}

extension View {
    /// Reads `settled`, the dictated words that have settled, as more settle; nil when not dictating.
    func announcesDictatedWords(_ settled: String?) -> some View {
        modifier(DictatedWordsAnnouncement(settled: settled))
    }
}

extension GhosttyComposerUITextView {
    /// Draws `changing`, the dictated words the recogniser may still change, in `color` with a dotted line, and
    /// the rest as typed text. What the user types next is plain.
    func showDictationChanging(_ changing: NSRange?, color: UIColor) {
        let length = textStorage.length
        let range = changing.flatMap { $0.length > 0 && NSMaxRange($0) <= length ? $0 : nil }
        guard range != shownDictationChanging || range != nil else { return }
        shownDictationChanging = range
        let textColor = textColor ?? .label
        let all = NSRange(location: 0, length: length)
        textStorage.beginEditing()
        textStorage.removeAttribute(.underlineStyle, range: all)
        textStorage.removeAttribute(.underlineColor, range: all)
        textStorage.addAttribute(.foregroundColor, value: textColor, range: all)
        if let range {
            textStorage.addAttributes([
                .foregroundColor: color,
                .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                .underlineColor: color
            ], range: range)
        }
        textStorage.endEditing()
        typingAttributes = [.font: font ?? VoiceMuxFont.uiTerminalInput, .foregroundColor: textColor]
    }
}
