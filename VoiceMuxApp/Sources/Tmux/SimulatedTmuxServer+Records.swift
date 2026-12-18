#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's window and pane records and layouts, and its reading of commands.
extension SimulatedTmuxServer {
    // MARK: Records

    func activePane(of window: Window) -> UInt64 {
        activePanes[window.id].flatMap { window.panes.contains($0) ? $0 : nil } ?? window.panes.first ?? 0
    }

    func windowRecord(_ window: Window) -> String {
        let active = window.id == activeWindow ? 1 : 0
        let size = "\(windowColumns(of: window)) \(rows)"
        return "$42 @\(window.id) \(active) %\(activePane(of: window)) \(size) \(layout(of: window)) "
            + "\(visibleLayout(of: window)) \(window.name)\n"
    }

    /// A zoom only counts with a pane to hide; tmux unzooms a window left with one.
    func isZoomed(_ window: Window) -> Bool {
        window.zoomed && window.panes.count > 1
    }

    /// The `%layout-change` tmux sends when `window`'s layout or zoom changes.
    func layoutChange(_ window: Window) -> String {
        // As tmux 3.8 does: `*` on the window on screen, `-` on the one shown before it, then `Z` when zoomed.
        let shown = window.id == activeWindow ? "*" : window.id == lastWindows.first ? "-" : ""
        let flags = shown + (isZoomed(window) ? "Z" : "")
        return "%layout-change @\(window.id) \(layout(of: window)) \(visibleLayout(of: window)) \(flags)\n"
    }

    /// The layout tmux shows: the whole window's, or the zoomed pane's alone, filling it.
    private func visibleLayout(of window: Window) -> String {
        guard isZoomed(window) else { return layout(of: window) }
        let body = "\(windowColumns(of: window))x\(rows),0,0,\(activePane(of: window))"
        return Self.checksum(body) + "," + body
    }

    /// A pane's state in the client's `list-panes -F` format, at a prompt or, on its alternate screen, in a
    /// full-screen program.
    func paneRecord(_ pane: UInt64, in window: Window) -> String {
        let width = width(of: pane, in: window)
        let rows = height(of: pane, in: window)
        let alternate = alternatePanes.contains(pane)
        // After printing its scrollback, the cursor waits under the last line, on the bottom row once the lines
        // fill the pane, and the rest is history. Grown taller, tmux keeps it under the last line. A full-screen
        // program leaves it on its last row.
        let printed = hasPrinted && scrollbackLines > 0
        let cursorY = alternate ? rows - 1 : printed ? min(printedRows(of: pane).count, rows - 1) : 0
        let history = printed ? max(windows.isEmpty ? 0 : printedRows(of: pane).count - (rows - 1), 0) : 0
        return "%\(pane);\(width);\(rows);0;\(cursorY);1;;;;\(alternate ? 1 : 0);4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(history);0;\(rows - 1);8,16;\(paneCommand(of: pane));/home/demo\n"
    }

    /// Whether `pane` fills `window`: its only pane, or the zoomed one.
    private func fills(_ pane: UInt64, _ window: Window) -> Bool {
        window.panes.count == 1 || (isZoomed(window) && activePane(of: window) == pane)
    }

    /// How wide tmux has `pane` of `window`: the window's width when it fills it or is stacked, its share of it side
    /// by side else.
    private func width(of pane: UInt64, in window: Window) -> Int {
        guard !fills(pane, window), !window.stacked else { return windowColumns(of: window) }
        let widths = spans(of: window)
        return window.panes.firstIndex(of: pane).map { widths[$0] } ?? columns
    }

    /// How many rows tmux gives `pane` of `window`: its cell's height, less a row when a `pane-border-status` line
    /// runs along the edge of the window it touches. Only those panes lose one: a pane under another has the row
    /// between them for its border.
    private func height(of pane: UInt64, in window: Window) -> Int {
        let border = options["pane-border-status"]
        guard !fills(pane, window), window.stacked, let index = window.panes.firstIndex(of: pane) else {
            return ["top", "bottom"].contains(border) ? rows - 1 : rows
        }
        let heights = spans(of: window)
        let onEdge = border == "top" ? index == 0 : border == "bottom" ? index == heights.count - 1 : false
        return heights[index] - (onEdge ? 1 : 0)
    }

    /// Every pane's width, by pane id.
    var paneWidths: [UInt64: Int] {
        Dictionary(uniqueKeysWithValues: windows.flatMap { window in
            window.panes.map { ($0, width(of: $0, in: window)) }
        })
    }

    /// Every pane's height, by pane id.
    var paneHeights: [UInt64: Int] {
        Dictionary(uniqueKeysWithValues: windows.flatMap { window in
            window.panes.map { ($0, height(of: $0, in: window)) }
        })
    }

    /// `pane`'s ruler program drawing its screen at `width` (`Redraw.rulerDelay`): home and clear, then a row of `=` as
    /// wide as the pane on every row but the last, where the cursor waits. Claude Code's (`Redraw.inkBoxDelay`) clears
    /// the screen and history and draws its box, inside a synchronized update.
    func rulerScreen(of pane: UInt64, width: Int) -> String {
        if redraw.inkBoxDelay != nil {
            let screen = inkScreen(width: width).joined(separator: "\\015\\012")
            return "%output %\(pane) " + Self.beginSynchronizedUpdate + Self.fullClear + screen
                + Self.endSynchronizedUpdate + "\n"
        }
        let row = String(repeating: "=", count: width)
        let screen = Array(repeating: row, count: rows - 1).joined(separator: "\\015\\012")
        return "%output %\(pane) \\033[H\\033[2J" + screen + "\\015\\012\n"
    }

    /// Claude Code's screen as Ink draws it at `width`: its reply's text wrapped at the width, each row full, then its
    /// input box as wide. Ink breaks the rows itself, so a pane shown wider than the width it drew at has them end
    /// short of its right edge, which the terminal can't join up.
    func inkScreen(width: Int) -> [String] {
        let width = max(width, 4)
        let words = Array(String(repeating: "Ink wraps this reply at the width it has. ", count: rows * width / 40 + 1))
        let text = (0..<max(rows - 4, 1)).map { row in String(words[row * width..<(row + 1) * width]) }
        let border = String(repeating: "─", count: width - 2)
        let prompt = "│ > " + String(repeating: " ", count: max(width - 5, 0)) + "│"
        return text + ["╭" + border + "╮", prompt, "╰" + border + "╯"]
    }

    /// How wide tmux keeps `window`: the client's width, or wider when its side-by-side panes need more, tmux
    /// keeping each a column wide with a column between each two.
    func windowColumns(of window: Window) -> Int {
        window.stacked ? columns : max(columns, 2 * window.panes.count - 1)
    }

    /// The sizes of `count` panes across `length`, less the cell tmux draws between each two. Side by side the last
    /// takes what's left over; stacked the first does, as tmux's split leaves the upper pane the odd row.
    private func spans(_ count: Int, across length: Int, stacked: Bool) -> [Int] {
        guard count > 1 else { return [length] }
        let each = (length - (count - 1)) / count
        let rest = length - (count - 1) - each * (count - 1)
        let others = Array(repeating: each, count: count - 1)
        return stacked ? [rest] + others : others + [rest]
    }

    /// The natural sizes of `window`'s panes along its split: widths side by side, heights stacked.
    private func naturalSpans(of window: Window) -> [Int] {
        spans(window.panes.count, across: window.stacked ? rows : windowColumns(of: window), stacked: window.stacked)
    }

    /// `window`'s pane widths, or heights when stacked, its first border where `resize-pane` left it.
    private func spans(of window: Window) -> [Int] {
        var spans = naturalSpans(of: window)
        guard spans.count > 1, let shift = borderShifts[window.id] else { return spans }
        let moved = min(max(shift, 1 - spans[0]), spans[1] - 1)
        spans[0] += moved
        spans[1] -= moved
        return spans
    }

    /// Moves `window`'s first border for `resize-pane -L` or `-R`, or `-U` or `-D` when stacked, by the count or one
    /// cell, or for `-x`, or `-y` when stacked, so `pane` is that many cells across, short of closing a pane; whether
    /// it was one. Only the first border moves: a size for a pane that tmux would get from a later one is not kept.
    mutating func moveBorder(of window: Window, _ words: [String], pane: UInt64) -> Bool {
        let (less, more) = window.stacked ? ("-U", "-D") : ("-L", "-R")
        let sign = words.contains(less) ? -1 : words.contains(more) ? 1 : 0
        let natural = naturalSpans(of: window)
        guard window.panes.count > 1 else { return false }
        var wanted = (borderShifts[window.id] ?? 0) + sign * (words.last.flatMap { Int($0) } ?? 1)
        let sizeFlag = words.firstIndex(of: window.stacked ? "-y" : "-x")
        if let sizeFlag, let size = words.dropFirst(sizeFlag + 1).first.flatMap({ Int($0) }) {
            switch window.panes.firstIndex(of: pane) {
            case 0: wanted = size - natural[0]
            case 1 where window.panes.count == 2: wanted = natural[1] - size
            default: return false
            }
        } else if sign == 0 {
            return false
        }
        borderShifts[window.id] = min(max(wanted, 1 - natural[0]), natural[1] - 1)
        return true
    }

    /// How many cells `pane` of `window` spans across its width, or its height when `stacked`, borders aside.
    func span(of pane: UInt64, in window: Window, stacked: Bool) -> Int {
        guard window.panes.count > 1, let index = window.panes.firstIndex(of: pane) else {
            return stacked ? rows : windowColumns(of: window)
        }
        return spans(of: window)[index]
    }

    /// tmux's layout string for `window`: its one pane, or its panes side by side (`{...}`) or stacked (`[...]`).
    private func layout(of window: Window) -> String {
        let spans = spans(of: window)
        let columns = windowColumns(of: window)
        let cells = zip(window.panes, spans).enumerated().map { index, pane in
            let offset = spans.prefix(index).reduce(0, +) + index
            return window.stacked
                ? "\(columns)x\(pane.1),0,\(offset),\(pane.0)"
                : "\(pane.1)x\(rows),\(offset),0,\(pane.0)"
        }.joined(separator: ",")
        let body = if window.panes.count > 1 {
            "\(columns)x\(rows),0,0" + (window.stacked ? "[\(cells)]" : "{\(cells)}")
        } else {
            "\(columns)x\(rows),0,0,\(window.panes.first ?? 0)"
        }
        return Self.checksum(body) + "," + body
    }

    /// tmux's `layout_checksum`.
    static func checksum(_ layout: String) -> String {
        var sum: UInt16 = 0
        for byte in layout.utf8 {
            sum = (sum >> 1) &+ ((sum & 1) << 15)
            sum = sum &+ UInt16(byte)
        }
        return String(format: "%04x", sum)
    }

    // MARK: Parsing

    /// The bytes `send-keys -H -t %<pane> <hex>...` sends a pane, as the client sends its input, or a key the app
    /// sends by name, or the text a paste's `set-buffer -b <name> -- "<text>"` puts in the buffer it pastes; nil for
    /// any other command.
    static func sentInput(in command: String) -> Data? {
        if command.hasPrefix("set-buffer -b ") { return pastedText(in: command) }
        let words = command.split(separator: " ").map(String.init)
        guard words.first == "send-keys" else { return nil }
        guard words.contains("-H") else { return namedKeyInput(in: words) }
        var bytes = Data()
        var index = 1
        while index < words.count {
            let word = words[index]
            if word == "-t" {
                index += 2
                continue
            }
            if word.hasPrefix("-") {
                index += 1
                continue
            }
            guard word.count == 2, let byte = UInt8(word, radix: 16) else { return nil }
            bytes.append(byte)
            index += 1
        }
        return bytes
    }

    /// The text of `set-buffer -b <name> -- "<text>"`, its octal escapes (`\042` for a quote) undone.
    private static func pastedText(in command: String) -> Data? {
        guard let open = command.range(of: #" -- ""#), command.hasSuffix("\""),
              open.upperBound < command.endIndex
        else { return nil }
        let quoted = Array(command[open.upperBound..<command.index(before: command.endIndex)].utf8)
        var bytes = Data()
        var index = 0
        while index < quoted.count {
            if quoted[index] == UInt8(ascii: "\\"), index + 3 < quoted.count,
               let digits = String(bytes: quoted[(index + 1)...(index + 3)], encoding: .ascii),
               let byte = UInt8(digits, radix: 8) {
                bytes.append(byte)
                index += 4
            } else {
                bytes.append(quoted[index])
                index += 1
            }
        }
        return bytes
    }

    /// What the pane `command` sends `input` to prints back, when panes echo their input (`echoesInput`), as
    /// `%output`: printable ASCII as it is, any other byte in tmux's octal escape. Empty otherwise.
    func echo(of input: Data, in command: String) -> String {
        let words = command.split(separator: " ").map(String.init)
        guard echoesInput, !input.isEmpty, let pane = target(words, "%") else { return "" }
        let text = input.map { byte in
            (0x20..<0x7f).contains(byte) && byte != UInt8(ascii: "\\")
                ? String(UnicodeScalar(byte)) : String(format: "\\%03o", byte)
        }.joined()
        return "%output %\(pane) \(text)\n"
    }

    /// The id after `-t` when it has `prefix`: `-t @2` is window 2, `-t %4` pane 4.
    /// A single-quoted tmux word's text.
    func unquoted(_ word: String) -> String {
        word.count >= 2 && word.hasPrefix("'") && word.hasSuffix("'") ? String(word.dropFirst().dropLast()) : word
    }

    /// The id after `-s`, as `target` reads `-t`'s.
    func source(_ words: [String], _ prefix: Character) -> UInt64? {
        guard let flag = words.firstIndex(of: "-s"), flag + 1 < words.count else { return nil }
        let value = words[flag + 1]
        guard value.first == prefix else { return nil }
        return UInt64(value.dropFirst())
    }

    func target(_ words: [String], _ prefix: Character) -> UInt64? {
        guard let flag = words.firstIndex(of: "-t"), flag + 1 < words.count else { return nil }
        let value = words[flag + 1]
        guard value.first == prefix else { return nil }
        return UInt64(value.dropFirst())
    }

    /// The single-quoted name in `command` (`new-window -n 'tests'`), as `TmuxSessionController.literalName`
    /// quotes it.
    func name(in command: String) -> String? {
        guard let open = command.firstIndex(of: "'"), let close = command.lastIndex(of: "'"), open < close else { return nil }
        return String(command[command.index(after: open)..<close])
            .replacingOccurrences(of: #"'\''"#, with: "'")
            .replacingOccurrences(of: "##", with: "#")
    }
}
#endif
