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
        "%layout-change @\(window.id) \(layout(of: window)) \(visibleLayout(of: window)) *\(isZoomed(window) ? "Z" : "")\n"
    }

    /// The layout tmux shows: the whole window's, or the zoomed pane's alone, filling it.
    private func visibleLayout(of window: Window) -> String {
        guard isZoomed(window) else { return layout(of: window) }
        let body = "\(windowColumns(of: window))x\(rows),0,0,\(activePane(of: window))"
        return Self.checksum(body) + "," + body
    }

    /// A pane's state in the client's `list-panes -F` format, at a prompt or, on its alternate screen, in a
    /// full-screen program. The zoomed pane fills its window, less a row under a `pane-border-status` line.
    func paneRecord(_ pane: UInt64, in window: Window) -> String {
        let width = width(of: pane, in: window)
        let rows = ["top", "bottom"].contains(options["pane-border-status"]) ? self.rows - 1 : self.rows
        let alternate = alternatePanes.contains(pane)
        // After printing its scrollback, the cursor waits under the last line, on the bottom row once the lines
        // fill the pane, and the rest is history. Grown taller, tmux keeps it under the last line. A full-screen
        // program leaves it on its last row.
        let printed = hasPrinted && scrollbackLines > 0
        let cursorY = alternate ? rows - 1 : printed ? min(printedRows(of: pane).count, rows - 1) : 0
        let history = printed ? max(windows.isEmpty ? 0 : printedRows(of: pane).count - (rows - 1), 0) : 0
        return "%\(pane);\(width);\(rows);0;\(cursorY);1;;;;\(alternate ? 1 : 0);4294967295;4294967295;0;1;0;0;0;0;0;0;0;0;\(history);0;\(rows - 1);8,16;\(paneCommand(of: pane));/home/demo\n"
    }

    /// How wide tmux has `pane` of `window`: the window's width when it fills it, its share of it side by side else.
    private func width(of pane: UInt64, in window: Window) -> Int {
        let fills = window.panes.count == 1 || (isZoomed(window) && activePane(of: window) == pane)
        let widths = columnWidths(of: window)
        return fills ? windowColumns(of: window) : window.panes.firstIndex(of: pane).map { widths[$0] } ?? columns
    }

    /// Every pane's width, by pane id.
    var paneWidths: [UInt64: Int] {
        Dictionary(uniqueKeysWithValues: windows.flatMap { window in
            window.panes.map { ($0, width(of: $0, in: window)) }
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
        max(columns, 2 * window.panes.count - 1)
    }

    /// The widths of `count` panes side by side across `width`, less the column tmux draws between each two; the
    /// last takes what's left over.
    private func columnWidths(_ count: Int, across width: Int) -> [Int] {
        guard count > 1 else { return [width] }
        let each = (width - (count - 1)) / count
        return Array(repeating: each, count: count - 1) + [width - (count - 1) - each * (count - 1)]
    }

    /// `window`'s pane widths, its first border where `resize-pane` left it.
    private func columnWidths(of window: Window) -> [Int] {
        var widths = columnWidths(window.panes.count, across: windowColumns(of: window))
        guard widths.count > 1, let shift = borderShifts[window.id] else { return widths }
        let moved = min(max(shift, 1 - widths[0]), widths[1] - 1)
        widths[0] += moved
        widths[1] -= moved
        return widths
    }

    /// Moves `window`'s first border for `resize-pane -L` or `-R`, by the count or one cell, short of closing a
    /// pane; whether it was one.
    mutating func moveBorder(of window: Window, _ words: [String]) -> Bool {
        let sign = words.contains("-L") ? -1 : words.contains("-R") ? 1 : 0
        guard sign != 0, window.panes.count > 1 else { return false }
        let natural = columnWidths(window.panes.count, across: windowColumns(of: window))
        let wanted = (borderShifts[window.id] ?? 0) + sign * (words.last.flatMap { Int($0) } ?? 1)
        borderShifts[window.id] = min(max(wanted, 1 - natural[0]), natural[1] - 1)
        return true
    }

    /// tmux's layout string for `window`: its one pane, or its panes side by side.
    private func layout(of window: Window) -> String {
        let widths = columnWidths(of: window)
        let body = if window.panes.count > 1 {
            "\(windowColumns(of: window))x\(rows),0,0{" + zip(window.panes, widths).enumerated().map { index, pane in
                let x = widths.prefix(index).reduce(0, +) + index
                return "\(pane.1)x\(rows),\(x),0,\(pane.0)"
            }.joined(separator: ",") + "}"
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
