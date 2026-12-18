#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's pane captures, as `capture-pane` answers them.
extension SimulatedTmuxServer {
    /// A pane that printed `scrollbackLines` lines, each with CR LF, has the last `rows - 1` on screen above the
    /// empty line the cursor waits on; the rest are its history. `-S -<n> -E -1` reads the last n history lines (`-S -`
    /// all of them), `-S -<n>` alone those and then the screen, `-P` pending output (none), and a plain capture the
    /// screen. On its alternate screen the screen is the full-screen program's and `-a` the primary screen kept
    /// behind it; on its primary screen `-a` has nothing. The history is the same on either screen.
    func capture(_ words: [String]) -> String {
        guard let pane = target(words, "%") else { return "" }
        let screenRows = rows
        let lines = printedRows(of: pane)
        // The cursor waits on an empty row below the lines, or at the end of a live region's last row.
        let cursorRow = liveRegions[pane] == nil ? 1 : 0
        let onScreen = Array(lines.suffix(screenRows - cursorRow)) + (cursorRow == 1 ? [""] : [])
        let history = Array(lines.dropLast(screenRows - cursorRow))
        let alternate = alternatePanes.contains(pane)
        if words.contains("-P") { return "" }
        if words.contains("-a") { return alternate ? onScreen.map { $0 + "\n" }.joined() : "" }
        let screen = alternate ? alternateRows(of: pane) : onScreen
        var shown = isHistoryShort ? Array(history.suffix(Self.lateHistoryTail)) : history
        guard let start = words.firstIndex(of: "-S") else { return screen.map { $0 + "\n" }.joined() }
        if start + 1 < words.count, let limit = Int(words[start + 1].dropFirst()), words[start + 1] != "-" {
            shown = Array(shown.suffix(limit))
        }
        // With no `-E` the capture runs on to the screen's end, as `read_pane` asks for.
        return (words.contains("-E") ? shown : shown + screen).map { $0 + "\n" }.joined()
    }

    /// `display-message '#{history_size} #{pane_height}'` for a pane, as `capture` splits its rows: the rows above
    /// the screen, and the screen's.
    func displayPaneHistory(_ command: Command) -> Reply? {
        guard command.text.contains("#{history_size}"), let pane = target(command.words, "%") else { return nil }
        let cursorRow = liveRegions[pane] == nil ? 1 : 0
        return ("", "\(max(0, printedRows(of: pane).count - (rows - cursorRow))) \(rows)\n")
    }

    /// The ruler program's screen as it last drew it, at the width it drew at, above the row its cursor waits on; it
    /// has no history, nor an alternate screen saved or output pending. Ink's box (`Redraw.inkBoxDelay`) likewise.
    func rulerCapture(_ words: [String]) -> String {
        guard !words.contains("-E"), !words.contains("-a"), !words.contains("-P"),
              let pane = target(words, "%"), let width = rulerWidths?[pane]
        else { return "" }
        if redraw.inkBoxDelay != nil { return inkScreen(width: width).map { $0 + "\n" }.joined() }
        return String(repeating: String(repeating: "=", count: width) + "\n", count: rows - 1) + "\n"
    }

    /// The pane's printed lines as rows of the windows' width, as tmux wraps them. The first pane of a server with
    /// a lost picture holds that picture's placeholder rows among them, in its colour, as `capture-pane -e` gives
    /// them: tmux keeps the placeholder text but never the upload. A held picture's are there once printed, with the
    /// prompt its live output ends on below them.
    func printedRows(of pane: UInt64) -> [String] {
        let wrapped = { (text: String) -> [String] in
            let characters = Array(text)
            return stride(from: 0, to: characters.count, by: self.columns).map {
                String(characters[$0..<min($0 + self.columns, characters.count)])
            }
        }
        // A wrapped path's copies follow the first pane's numbered lines, as `scrollbackOutput` prints them.
        let path = pane == windows.first?.panes.first ? wrappedPath.map(wrappedPathRows) ?? [] : []
        let numbered = (1..<lineCount(of: pane) + 1).flatMap { wrapped(line($0, of: pane)) } + path
            + (liveRegions[pane] ?? [])
        guard let lostPictureID, pictureHeld == nil || picturePrinted, pane == windows.first?.panes.first else {
            return numbered
        }
        let picture = "\u{1b}[38;5;\(lostPictureID)m" + String(repeating: "\u{10EEEE}", count: 12) + "\u{1b}[39m"
        let block = ["$ kitty-img photo.png"] + Array(repeating: picture, count: 3)
        guard pictureHeld == nil else { return numbered + block + ["$"] }
        // `scrollbackOutput` printed the lost picture after the scrollback's lines; lines streamed since come below.
        let historyRows = (1..<scrollbackLines + 1).flatMap { wrapped(line($0, of: pane)) }.count
        let after: [String] = (1...12).flatMap { wrapped("after \($0)") }
        return Array(numbered.prefix(historyRows)) + block + after + Array(numbered.dropFirst(historyRows))
    }
}
#endif
