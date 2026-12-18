import Foundation

/// The draft while dictation runs and the user may still edit it. New words go in at the caret, wherever it is.
///
/// The recogniser hands back everything heard since dictation began each time it hears more, and may still change
/// any of it. Only the words heard since the user last moved the caret or edited are open to change: they sit in
/// `range`, just before the caret. Moving the caret or editing keeps everything heard so far as the user's own
/// text, which the recogniser never changes again, and the next words go in at the new caret. Ranges are UTF-16
/// offsets, as a text view's are.
struct GhosttyComposerDictationSpot: Equatable {
    /// The draft as shown.
    private(set) var text: String
    /// The open words, with the space put before or after them to part them from the draft.
    private(set) var range: NSRange
    /// The selection to show: the caret just after the open words, or what the user selected.
    private(set) var selection: NSRange
    /// How many of the heard words are already the user's text.
    private var keptWords = 0
    private var heardWords: [String] = []
    /// The open words alone, for which of them may still change.
    private var live = GhosttyComposerLiveDictation(snapshot: "")
    /// Where the open words start within `range`, after any space put before them.
    private var leadingSpace = 0
    /// The space put after the open words, before the draft's next word.
    private var trailingSpace = 0

    init(text: String, caret: NSRange) {
        self.text = text
        let location = min(NSMaxRange(caret), text.utf16.count)
        range = NSRange(location: location, length: 0)
        selection = NSRange(location: location, length: 0)
    }

    /// Where the open words end, before any space put after them: where the caret follows them.
    var caret: NSRange { NSRange(location: NSMaxRange(range) - trailingSpace, length: 0) }

    /// The open words that may still change: the word being spoken, in the text's offsets.
    var changingRange: NSRange {
        let words = String(live.text)
        let changing = String(live.changingText).utf16.count
        let start = range.location + leadingSpace + words.utf16.count - changing
        return NSRange(location: start, length: changing)
    }

    /// The open words that have settled, for VoiceOver to read as they come.
    var settledWords: String { live.settledHeard }

    /// Takes all the words heard since dictation began. The words since the last edit replace the open ones.
    mutating func hear(_ transcript: String) {
        heardWords = transcript.split(whereSeparator: \.isWhitespace).map(String.init)
        let open = heardWords.dropFirst(keptWords).joined(separator: " ")
        live.update(draft: open)

        let draft = text as NSString
        let before = NSRange(location: 0, length: range.location)
        let afterStart = NSMaxRange(range)
        let after = NSRange(location: afterStart, length: draft.length - afterStart)
        let previous = before.length > 0 ? draft.substring(with: NSRange(location: before.length - 1, length: 1)) : ""
        let next = after.length > 0 ? draft.substring(with: NSRange(location: afterStart, length: 1)) : ""
        let lead = !open.isEmpty && !previous.isEmpty && !Self.isSpace(previous) ? " " : ""
        let trail = !open.isEmpty && !next.isEmpty && !Self.isSpace(next) ? " " : ""
        let replacement = lead + open + trail

        let old = range
        let caretFollows = selection == caret
        text = draft.replacingCharacters(in: old, with: replacement)
        leadingSpace = lead.utf16.count
        trailingSpace = trail.utf16.count
        range = NSRange(location: old.location, length: replacement.utf16.count)
        selection = caretFollows ? caret : Self.selection(selection, after: old, becomes: range)
    }

    /// The user's edit: what was heard is kept as their text, and the next words go in after the edit.
    mutating func edit(_ edited: NSRange, replacement: String) {
        keepHeardWords()
        let draft = text as NSString
        // Not NSIntersectionRange: it turns an empty range at the end of the text into {0, 0}.
        let location = min(max(edited.location, 0), draft.length)
        let clamped = NSRange(location: location, length: min(max(edited.length, 0), draft.length - location))
        text = draft.replacingCharacters(in: clamped, with: replacement)
        let caret = clamped.location + replacement.utf16.count
        range = NSRange(location: caret, length: 0)
        selection = range
    }

    /// The user moved the caret or selected: what was heard is kept, and the next words go in at the new caret.
    mutating func selectionChanged(to newSelection: NSRange) {
        guard newSelection != selection else { return }
        keepHeardWords()
        let location = min(NSMaxRange(newSelection), text.utf16.count)
        range = NSRange(location: location, length: 0)
        selection = newSelection
    }

    private mutating func keepHeardWords() {
        keptWords = max(keptWords, heardWords.count)
        live = GhosttyComposerLiveDictation(snapshot: "")
        leadingSpace = 0
        trailingSpace = 0
    }

    /// A selection away from the open words keeps its place in the text as they change.
    private static func selection(_ selection: NSRange, after old: NSRange, becomes new: NSRange) -> NSRange {
        let delta = new.length - old.length
        func moved(_ point: Int) -> Int { point > old.location ? max(point + delta, new.location) : point }
        let start = moved(selection.location)
        return NSRange(location: start, length: max(0, moved(NSMaxRange(selection)) - start))
    }

    private static func isSpace(_ character: String) -> Bool {
        character.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains)
    }
}
