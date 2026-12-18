#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// What the simulated server's panes print: numbered lines, scrollback, and a wrapped path.
extension SimulatedTmuxServer {
    /// The `number`th line `pane` prints: it names both, then runs to `lineWidth` when that is set, with the
    /// line's number all along it, so every row it wraps to is its own, and ends with `lineEnd` when that fits.
    func line(_ number: Int, of pane: UInt64) -> String {
        let text = "pane \(pane) line \(number)"
        guard let lineWidth, lineWidth > text.count else { return text }
        let words = " more of line \(number)"
        let end = lineWidth - text.count > lineEnd.count ? lineEnd : ""
        let body = String((text + String(repeating: words, count: lineWidth / words.count + 1)).prefix(lineWidth - end.count))
        return body + end
    }

    /// `%output` for `scrollbackLines` numbered lines in every pane, each naming its pane. With a wrapped path the
    /// first pane prints those lines first, as history above the path's copies.
    var scrollbackOutput: String {
        if let wrappedPath, let pane = windows.first?.panes.first {
            let history = scrollbackLines > 0
                ? (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() : ""
            return "%output %\(pane) " + history + wrappedPathOutput(wrappedPath) + "\n"
        }
        if let lostPictureID, pictureHeld == nil, let pane = windows.first?.panes.first {
            // Three rows of twelve placeholders in the picture's colour, under a prompt line. With scrollback, that
            // many numbered lines come before it and twelve after, so the picture sits mid-screen with history above.
            let row = "\\033[38;5;\(lostPictureID)m" + String(repeating: "\u{10EEEE}", count: 12) + "\\033[39m\\015\\012"
            let before = scrollbackLines > 0 ? (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() : ""
            let after = scrollbackLines > 0 ? (1...12).map { "after \($0)\\015\\012" }.joined() : ""
            let upload = uploadsPicture
                ? Self.pictureUpload(id: lostPictureID, tall: uploadsTallPicture, interleaved: interleavesPictureFrame) : ""
            return "%output %\(pane) " + before + "$ kitty-img photo.png\\015\\012" + upload + String(repeating: row, count: 3)
                + after + "$ \n"
        }
        guard scrollbackLines > 0 else { return "" }
        return windows.flatMap(\.panes).map { pane in
            "%output %\(pane) " + (1...scrollbackLines).map { line($0, of: pane) + "\\015\\012" }.joined() + "\n"
        }.joined()
    }

    /// `path` again and again down the screen, each copy wrapped across rows at the windows' width: printed
    /// whole for the terminal to wrap, or broken into full rows by the program (`wrapsPathItself`).
    private func wrappedPathOutput(_ path: String) -> String {
        let (copy, copies) = wrappedPathCopy(path)
        return Array(repeating: copy.map { $0 + "\\015\\012" }.joined(), count: copies).joined()
    }

    /// The rows `wrappedPathOutput` leaves on the screen, as `capture-pane` gives them: each copy's rows at the
    /// windows' width, copy after copy.
    func wrappedPathRows(_ path: String) -> [String] {
        let (copy, copies) = wrappedPathCopy(path)
        let rows = copy.flatMap { line in
            let characters = Array(line)
            return stride(from: 0, to: characters.count, by: columns).map {
                String(characters[$0..<min($0 + columns, characters.count)])
            }
        }
        return Array(Array(repeating: rows, count: copies).joined())
    }

    /// One copy of `path` as the program prints it, its lines, and how many copies fill the screen.
    private func wrappedPathCopy(_ path: String) -> (lines: [String], copies: Int) {
        let copy: [String]
        if wrapsPathItself {
            var parts = [String(path.prefix(columns))]
            var rest = path.dropFirst(columns)
            while !rest.isEmpty {
                let indent = wrapsPathBare ? 0 : 2
                parts.append(String(repeating: " ", count: indent) + rest.prefix(columns - indent))
                rest = rest.dropFirst(columns - indent)
            }
            copy = parts
        } else {
            copy = [path]
        }
        let rowsPerCopy = wrapsPathItself ? copy.count : (path.count + columns - 1) / columns
        return (copy, max(1, (rows - 1) / max(rowsPerCopy, 1)))
    }
}
#endif
