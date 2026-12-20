extension GhosttyKeptScrollAnchor {
    /// Whether `screen`'s rows from `top` on are most of the anchor's: more than half of its rows with text, each
    /// whole and in its place, with `minimumKeyLength` of text between them. A program that repaints its whole screen
    /// rewrites some rows each time (Claude Code's status line and spinner, a clock), so a place whose top rows took
    /// one in was never found by all of them. Row by row, so not across a reprint at another width, which the joined
    /// rows find (`rowsStarting(in:from:)`). Two different rows at least, the text counted once each: a lone row, or
    /// one repeated (a rule, a log line), is in many places, and the wrong one would be a jump. All of the anchor's
    /// rows on the screen: a rewritten row is there and different, one past the screen's end says nothing.
    func rowsMostlyMatch(_ screen: [String], at top: Int) -> Bool {
        guard top >= 0, top + topRows.count <= screen.count else { return false }
        var rowsWithText = 0
        var matched = 0
        var matchedRows: Set<String> = []
        for (index, row) in topRows.enumerated() {
            let kept = Self.normalized(row)
            guard !kept.isEmpty else { continue }
            rowsWithText += 1
            guard Self.normalized(screen[top + index]) == kept else { continue }
            matched += 1
            matchedRows.insert(kept)
        }
        return matched * 2 > rowsWithText && matchedRows.count >= 2
            && matchedRows.reduce(0) { $0 + $1.count } >= Self.minimumKeyLength
    }

    /// Where the anchor's rows start on one screen of a search (`GhosttyManagedSurface.findRows`), `shown` being
    /// the screen's rows from history row `start` on: `joined`, the rows where all of them start, compared without
    /// spaces or line breaks so a reprint at another width still has them; `mostly`, those where most of them do
    /// (`rowsMostlyMatch`).
    func rowsStarting(in shown: [String], from start: UInt64) -> (joined: [UInt64], mostly: [UInt64]) {
        let key = Array(Self.normalized(topRows.joined()))
        let mostly = shown.indices.filter { rowsMostlyMatch(shown, at: $0) }.map { start + UInt64($0) }
        guard !key.isEmpty else { return ([], mostly) }
        // The screen's text without spaces or breaks, with the row each character is on.
        var text: [Character] = []
        var rowOf: [Int] = []
        for (index, row) in shown.enumerated() {
            for character in Self.normalized(row) {
                text.append(character)
                rowOf.append(index)
            }
        }
        guard text.count >= key.count else { return ([], mostly) }
        let joined = (0...(text.count - key.count))
            .filter { text[$0] == key[0] && Array(text[$0..<($0 + key.count)]) == key }
            .map { start + UInt64(rowOf[$0]) }
        return (joined, mostly)
    }
}
