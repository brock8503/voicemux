import Foundation

/// The draft stays editable while dictation runs: heard words go in at the caret, and the user's edits are kept.
extension GhosttyComposerModel {
    /// The field's caret, or the end of the draft when the field never had one or it no longer fits.
    func caretForDictation() -> NSRange {
        let length = (draft as NSString).length
        return draftSelection.flatMap { NSMaxRange($0) <= length ? $0 : nil }
            ?? NSRange(location: length, length: 0)
    }

    /// Takes the draft the controller made from the latest hearing: `snapshot`, the draft when dictation started,
    /// then everything heard. Only the heard words go to the spot.
    func heardDictation(_ transcript: String, after snapshot: String) {
        guard var spot = dictationSpot else { return }
        let skipped = snapshot.split(whereSeparator: \.isWhitespace).count
        spot.hear(transcript.split(whereSeparator: \.isWhitespace).dropFirst(skipped).joined(separator: " "))
        isApplyingDictation = true
        dictationSpot = spot
        insertedCaret = (spot.text, spot.selection)
        draftSelection = spot.selection
        draft = spot.text
        isApplyingDictation = false
    }

    /// The user moved the caret or selected while dictating.
    func dictationSelectionChanged(_ selection: NSRange) {
        dictationSpot?.selectionChanged(to: selection)
    }

    /// The draft changed while dictating, not by dictation: the user typed, deleted, pasted or picked a spelling.
    func dictationDraftEdited() {
        guard var spot = dictationSpot, spot.text != draft else { return }
        let edit = Self.edit(from: spot.text, to: draft, caret: draftSelection)
        spot.edit(edit.range, replacement: edit.replacement)
        dictationSpot = spot
    }

    /// The one edit that turns `old` into `new`: the range of `old` replaced and its replacement. Where a run of
    /// the same characters leaves it unclear, the edit is taken to end at `caret`, where typing leaves the caret.
    static func edit(from old: String, to new: String, caret: NSRange?) -> (range: NSRange, replacement: String) {
        let oldUnits = Array(old.utf16)
        let newUnits = Array(new.utf16)
        let shorter = min(oldUnits.count, newUnits.count)
        var prefix = 0
        while prefix < shorter, oldUnits[prefix] == newUnits[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
              oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix] {
            suffix += 1
        }
        let removed = oldUnits.count - prefix - suffix
        let inserted = newUnits.count - prefix - suffix
        // Only a pure insertion or deletion can slide along a run of the same characters and stay the same edit.
        if let caret, caret.length == 0, caret.location <= newUnits.count, (removed == 0) != (inserted == 0) {
            var slid = (prefix: prefix, suffix: suffix)
            // Slide left one unit at a time while the unit before the edit equals the edit's last unit.
            while newUnits.count - slid.suffix > caret.location, slid.prefix > 0 {
                let last = inserted > 0
                    ? newUnits[newUnits.count - slid.suffix - 1] : oldUnits[oldUnits.count - slid.suffix - 1]
                guard oldUnits[slid.prefix - 1] == last else { break }
                slid = (slid.prefix - 1, slid.suffix + 1)
            }
            if newUnits.count - slid.suffix == caret.location {
                prefix = slid.prefix
                suffix = slid.suffix
            }
        }
        let range = NSRange(location: prefix, length: oldUnits.count - prefix - suffix)
        let replacement = (new as NSString).substring(
            with: NSRange(location: prefix, length: newUnits.count - prefix - suffix)
        )
        return (range, replacement)
    }
}
