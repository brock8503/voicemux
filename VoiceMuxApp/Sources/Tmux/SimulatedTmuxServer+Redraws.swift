#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's redraws: what each of its `Redraw` ways prints, and when.
extension SimulatedTmuxServer {
    /// The width of the wider second client (`Redraw.wideClientAfter`).
    static let wideClientColumns = 120

    /// Erase the screen, erase the history (`ESC[3J`) and home the cursor: Ink's full clear before a reprint.
    static let fullClear = "\\033[2J\\033[3J\\033[H"
    /// The start and end of a synchronized update (DEC private mode 2026).
    static let beginSynchronizedUpdate = "\\033[?2026h"
    static let endSynchronizedUpdate = "\\033[?2026l"
    /// Switch to the alternate screen, saving the cursor, as vim does on start.
    static let enterAlternateScreen = "\\033[?1049h"
    /// Switch back to the primary screen, restoring the cursor, as vim does on quitting.
    static let leaveAlternateScreen = "\\033[?1049l"
    /// The frames of the busy pane's spinner.
    static let spinnerFrames = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")

    /// The pane the redraws happen in: the active pane of the window on screen.
    var busyPane: UInt64 {
        windows.first { $0.id == activeWindow }.map { activePane(of: $0) } ?? windows.first?.panes.first ?? 0
    }

    /// How many numbered lines `pane` has printed: its scrollback and any it streamed after.
    func lineCount(of pane: UInt64) -> Int {
        scrollbackLines + streamedLines[pane, default: 0]
    }

    /// What the panes send after the windows change size, each after the delay before it: `Redraw.redrawDelay` later,
    /// a pane on its alternate screen fills it again at the new size, and with `reprintsOnResize` every other
    /// pane reprints.
    func redrawAfterResize() -> [(Duration, String)] {
        let panes = windows.flatMap(\.panes)
        let full = panes.filter(alternatePanes.contains).map { "%output %\($0) " + alternateScreen(of: $0) + "\n" }
        var redraws = reprint(of: redraw.reprintsOnResize ? panes.filter { !alternatePanes.contains($0) } : [])
        guard !full.isEmpty || !redraws.isEmpty else { return [] }
        if redraws.isEmpty { redraws = [(.zero, "")] }
        redraws[0] = (redraw.redrawDelay, full.joined() + redraws[0].1)
        return redraws
    }

    /// `panes` clearing their screens and history and printing all their lines again, paced over
    /// `reprintPacing` (or the `syncBlock`, which the reprint then starts and ends), each part after the delay
    /// before it. The first part goes at once; every pane ends as it was, with its cursor below its last line.
    func reprint(of panes: [UInt64]) -> [(Duration, String)] {
        guard !panes.isEmpty else { return [] }
        let span = redraw.syncBlock ?? redraw.reprintPacing
        let parts = max(1, Int(span / redraw.reprintFrame))
        let interval = span / parts
        let pieces = panes.map { pane in
            [Self.fullClear] + (1..<lineCount(of: pane) + 1).map { line($0, of: pane) + "\\015\\012" }
        }
        var reprint: [(Duration, String)] = (0..<parts).map { part in
            let text = zip(panes, pieces).map { pane, pieces in
                var data = pieces[part * pieces.count / parts..<(part + 1) * pieces.count / parts].joined()
                if part == 0, redraw.syncBlock != nil { data = Self.beginSynchronizedUpdate + data }
                return data.isEmpty ? "" : "%output %\(pane) \(data)\n"
            }.joined()
            return (part == 0 ? .zero : interval, text)
        }
        if redraw.syncBlock != nil {
            // The block ends a whole span after it starts.
            reprint.append((interval, panes.map { "%output %\($0) \(Self.endSynchronizedUpdate)\n" }.joined()))
        }
        return reprint
    }

    /// How many rows the pipeline dashboard paints (`pipelineRepaint`), more than a screen holds.
    static let pipelineRows = 98

    /// The pipeline dashboard's `count`th repaint, byte for byte as swarm/pipeline/pipeline-tui.py writes it: in one
    /// synchronized update, the cursor home, the screen and its history cleared, then every row joined by CR LF,
    /// with none after the last, so what doesn't fit scrolls into the history. Every third row carries the count, as
    /// its clock and counters change between repaints; the rest stay as they were. Each names its row as a `line`, so
    /// the scroll probe reads the top line of the picture drawn (`GhosttyScrollFrameOracle`).
    func pipelineRepaint(_ count: Int) -> String {
        let rows = (0..<Self.pipelineRows).map { row in
            let mark = redraw.pipelineMarks ? GhosttyRowMarks.escape(row: row, repaint: count) : ""
            return mark + (row % 3 == 0 ? "\\033[1mpipe line \(row) tick \(count)\\033[0m" : "pipe line \(row) steady")
        }
        return "%output %\(busyPane) " + Self.beginSynchronizedUpdate + "\\033[H\\033[2J\\033[3J"
            + rows.joined(separator: "\\015\\012") + Self.endSynchronizedUpdate + "\n"
    }

    /// The busy pane prints one more numbered line, first erasing its cursor's row, where a spinner may be.
    mutating func streamLine() -> String {
        let pane = busyPane
        streamedLines[pane, default: 0] += 1
        return "%output %\(pane) \\015\\033[2K" + line(lineCount(of: pane), of: pane) + "\\015\\012\n"
    }

    /// The busy pane's spinner at its `tick`th frame, drawn over its cursor's row without moving down.
    func spinnerFrame(_ tick: Int) -> String {
        let frame = Self.spinnerFrames[tick % Self.spinnerFrames.count]
        let text = "\\015\\033[2K\(frame) Working \(tick)"
        guard redraw.spinnerSync else { return "%output %\(busyPane) \(text)\n" }
        return "%output %\(busyPane) \(Self.beginSynchronizedUpdate)\(text)\(Self.endSynchronizedUpdate)\n"
    }

    /// The busy pane's straddling live region at its `number`th frame: from the second on, up `straddleRows - 1`
    /// rows erasing each (the terminal stops at the screen's top), then every row of the region again, the cursor
    /// left at the end of its last row.
    func straddleFrame(_ number: Int) -> String {
        guard let regionRows = redraw.straddleRows, regionRows > 0 else { return "" }
        let pane = busyPane
        let erase = number == 0 ? "" : String(repeating: "\\033[2K\\033[1A", count: regionRows - 1) + "\\033[2K\\033[G"
        let region = (1...regionRows).map { "pane \(pane) live \(number) row \($0)" }.joined(separator: "\\015\\012")
        return "%output %\(pane) " + erase + region + "\n"
    }

    /// The busy pane goes to its alternate screen and fills it, as vim does on start; `list-panes` reports it
    /// there from now on.
    mutating func enterAlternateScreen() -> String {
        let pane = busyPane
        alternatePanes.insert(pane)
        return "%output %\(pane) " + Self.enterAlternateScreen + alternateScreen(of: pane) + "\n"
    }

    /// The busy pane leaves its alternate screen, as vim does on quitting: the terminal shows the primary screen
    /// it kept, with the cursor back on its row, and the shell redraws its prompt's row there. `list-panes` reports
    /// it on the primary screen from now on. Nothing when the pane isn't on its alternate screen.
    mutating func leaveAlternateScreen() -> String {
        let pane = busyPane
        guard alternatePanes.remove(pane) != nil else { return "" }
        return "%output %\(pane) " + Self.leaveAlternateScreen + "\\015\\033[2K\n"
    }

    /// `alternateScreen(of:width:)` in the parts `Redraw.altChunks` sends it in, the clear with the first rows (after
    /// the last row, with `footerFirst`); one part when it isn't set.
    func alternateScreenParts(of pane: UInt64, width: Int) -> [String] {
        guard let chunks = redraw.altChunks, rows > 1 else { return [alternateScreen(of: pane, width: width)] }
        var all = (1...rows).map { row in "\\033[\(row);1H" + String("pane \(pane) alternate row \(row)".prefix(width)) }
        if chunks.footerFirst { all.insert(all.removeLast(), at: 0) }
        let size = (all.count + chunks.count - 1) / chunks.count
        let parts = stride(from: 0, to: all.count, by: size).map { all[$0..<min($0 + size, all.count)].joined() }
        return ["\\033[H\\033[2J" + parts[0]] + parts.dropFirst()
    }

    /// A full-screen program's screen at the windows' size (or `width`): cleared, then each row placed and written,
    /// cut to the width so no row wraps and the screen never scrolls.
    func alternateScreen(of pane: UInt64, width: Int? = nil) -> String {
        "\\033[H\\033[2J" + alternateRows(of: pane, width: width).enumerated().map { index, text in
            "\\033[\(index + 1);1H" + text
        }.joined() + (redraw.alternateBlankLastRow ? "\\033[H" : "")
    }

    /// The text of each row of the full-screen program's screen, cut to the windows' width (or `width`); the last
    /// row blank with `Redraw.alternateBlankLastRow`.
    func alternateRows(of pane: UInt64, width: Int? = nil) -> [String] {
        (1...max(rows, 1)).map { row in
            redraw.alternateBlankLastRow && row == rows && rows > 1
                ? "" : String("pane \(pane) alternate row \(row)".prefix(width ?? columns))
        }
    }

    /// The busy pane's live region at its `tick`th frame (`Redraw.inkRows`): from the second frame on, up over the
    /// region's rows erasing each, then the numbered lines due since the last frame, then the region again, the cursor
    /// left at the end of its last row; inside a synchronized update with `Redraw.syncFrames`.
    mutating func inkFrame(_ tick: Int) -> String {
        guard let regionRows = redraw.inkRows else { return "" }
        let pane = busyPane
        let erase = liveRegions[pane] == nil
            ? "" : "\\015" + String(repeating: "\\033[2K\\033[1A", count: regionRows - 1) + "\\033[2K\\033[G"
        let due = Self.due(tick, rate: redraw.inkStream, perSecond: redraw.inkFPS)
        var printed = ""
        for _ in 0..<due {
            streamedLines[pane, default: 0] += 1
            printed += line(lineCount(of: pane), of: pane) + "\\015\\012"
        }
        let region = inkRegion(tick, rows: regionRows)
        liveRegions[pane] = region
        let hide = redraw.inkHidesCursor ? "\\033[?25l" : ""
        return "%output %\(pane) " + synchronized(hide + erase + printed + region.joined(separator: "\\015\\012")) + "\n"
    }

    /// The rows of a live region like Claude Code's, `rows` of them, each shorter than the windows' width so none
    /// wraps: a spinner with the time, an empty row, a box of task rows and an input row, and a hint. No row says
    /// `line`, so the soak's probe never takes one for a numbered line.
    func inkRegion(_ tick: Int, rows: Int) -> [String] {
        let width = max(min(columns - 1, 60), 12)
        let frame = Self.spinnerFrames[tick % Self.spinnerFrames.count]
        let border = String(repeating: "─", count: width - 2)
        let tasks = (0..<max(rows - 5, 0)).map { task in
            "│ " + (task == tick / 30 % max(rows - 5, 1) ? "◼" : "◻") + " task \(task + 1) step \(tick / 7)"
        }
        let all = ["\(frame) Working… (\(tick / max(redraw.inkFPS, 1))s · esc to interrupt)", "", "╭" + border + "╮"]
            + tasks + ["│ > ", "╰" + border + "╯"]
        return Array(all.prefix(rows)).map { String($0.prefix(width)) }
    }

    /// A full-screen program on the alternate screen, by what it does to the terminal.
    enum AlternateProgram: String, Sendable, CaseIterable {
        /// Like vim: enters with mode 1049 (saving the cursor and clearing), draws its screen, then edits it a cell
        /// range at a time with cursor addressing and updates its status row.
        case editor
        /// Like htop or top: enters with 1049 and writes every row again each frame.
        case repaint
        /// Like less: enters with 1047 (or 47 on every other entry), no clear on entry or exit, draws a page and
        /// moves it a row a frame; leaving shows the primary screen as it was.
        case pager
        /// Enters, draws its screen and leaves, all within one output burst, as a program that fails at once does.
        case burst

        /// Its enter and leave sequences on its `entry`th run.
        func modes(entry: Int) -> (enter: String, leave: String) {
            switch self {
            case .pager:
                let mode = entry.isMultiple(of: 2) ? "1047" : "47"
                return ("\\033[?\(mode)h", "\\033[?\(mode)l")
            case .editor, .repaint, .burst:
                return (SimulatedTmuxServer.enterAlternateScreen, SimulatedTmuxServer.leaveAlternateScreen)
            }
        }
    }

    /// The first row of every simulated alternate screen starts with this, so the soak's probe can tell where the
    /// program's screen is laid out (`GhosttyScrollFrame.alternateTopRow`) without knowing which program runs.
    static let alternateTopMarker = "alt1 "

    /// The busy pane's alternate-screen program at its `tick`th frame (`Redraw.altProgram`): it enters on its run's
    /// first frame, draws, and with `Redraw.altToggle` quits for as long as it ran, then runs again.
    mutating func alternateFrame(_ tick: Int) -> String {
        guard let program = redraw.altProgram else { return "" }
        let pane = busyPane
        let span = redraw.altToggle.map { max(Int($0 * Double(redraw.altFPS)), 1) }
        let run = span.map { tick / $0 } ?? 0
        let first = span.map { tick % $0 == 0 } ?? (tick == 0)
        let modes = program.modes(entry: run / 2)
        if program == .burst {
            // Once a run, all at once.
            guard first, run.isMultiple(of: 2) else { return "" }
            return "%output %\(pane) " + modes.enter + "\\033[H\\033[2J" + alternateRows(tick, program) + modes.leave
                + "\n"
        }
        if !run.isMultiple(of: 2) {
            // Quit for now: back to the primary screen once, and the shell's prompt row again.
            guard alternatePanes.remove(pane) != nil else { return "" }
            return "%output %\(pane) " + modes.leave + (program == .pager ? "" : "\\015\\033[2K") + "\n"
        }
        let enters = alternatePanes.insert(pane).inserted
        let enter = enters ? modes.enter + (program == .pager ? "" : "\\033[H\\033[2J") : ""
        let body: String
        switch program {
        case .editor where !enters:
            // One edit on a row, then the status row, each addressed.
            let row = 2 + tick % max(rows - 2, 1)
            body = "\\033[\(row);6H" + "edit \(tick)" + "\\033[K" + "\\033[\(rows);1H" + "-- INSERT -- \(tick)" + "\\033[K"
                + "\\033[\(row);10H"
        case .pager where !enters:
            body = "\\033[H" + alternateRows(tick, program)
        default:
            body = (program == .pager ? "\\033[H" : "") + alternateRows(tick, program)
        }
        return "%output %\(pane) " + enter + synchronized(body) + "\n"
    }

    /// Every row of the alternate screen, each placed by cursor addressing and cut to the width, so it never wraps
    /// or scrolls; the first starts with `alternateTopMarker`.
    func alternateRows(_ tick: Int, _ program: AlternateProgram) -> String {
        let width = max(columns - 1, 8)
        return (1...max(rows, 1)).map { row in
            let text: String
            switch program {
            case .repaint:
                let load = (tick * 7 + row * 13) % 100
                text = "alt\(row) [" + String(repeating: "|", count: load * max(width - 24, 0) / 100) + "\(load)%] t\(tick)"
            case .pager:
                text = "alt\(row) page row \(row + tick)"
            case .editor, .burst:
                text = row == 1 ? "alt1 file" : row == rows ? "\"file\" \(rows)L" : "alt\(row) ~ text \(row)"
            }
            return "\\033[\(row);1H" + String(text.prefix(width)) + "\\033[K"
        }.joined()
    }

    /// The appending pane's `tick`th part (`Redraw.appendRate`): the numbered lines due since the last.
    mutating func appendPart(_ tick: Int) -> String {
        guard let rate = redraw.appendRate else { return "" }
        let perSecond = max(Int(Duration.seconds(1) / redraw.appendInterval), 1)
        let pane = busyPane
        let due = Self.due(tick, rate: rate, perSecond: perSecond)
        guard due > 0 else { return "" }
        let text = (0..<due).map { _ in
            streamedLines[pane, default: 0] += 1
            return line(lineCount(of: pane), of: pane) + "\\015\\012"
        }.joined()
        return "%output %\(pane) " + text + "\n"
    }

    /// The busy pane's `tick`th part of its long lines (`Redraw.longLineRate`): the characters due since the last,
    /// with a line break after each line's last.
    mutating func longLinePart(_ tick: Int) -> String {
        guard let rate = redraw.longLineRate else { return "" }
        let perSecond = max(Int(Duration.seconds(1) / redraw.appendInterval), 1)
        let width = max(lineWidth ?? 80, 1)
        var due = Self.due(tick, rate: rate, perSecond: perSecond)
        var text = ""
        while due > 0 {
            let count = min(due, width - longLinePrinted)
            text += String(repeating: "=", count: count)
            longLinePrinted += count
            due -= count
            if longLinePrinted == width {
                text += "\\015\\012"
                longLinePrinted = 0
            }
        }
        return text.isEmpty ? "" : "%output %\(busyPane) " + text + "\n"
    }

    /// The appending pane's bottom `Redraw.regionClearRows` lines erased (up from the cursor's empty row, then to
    /// the end of the screen) and printed again.
    func regionClear() -> String {
        let pane = busyPane
        let count = min(Redraw.regionClearRows, lineCount(of: pane))
        guard count > 0 else { return "" }
        let last = lineCount(of: pane)
        let lines = ((last - count + 1)...last).map { line($0, of: pane) + "\\015\\012" }.joined()
        return "%output %\(pane) " + synchronized("\\033[\(count)A\\033[J" + lines) + "\n"
    }

    /// A replay fixture's parts, in order; none when it can't be read.
    static func replayParts(atPath path: String) -> [(at: Duration, data: String)] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return replayParts(text)
    }

    static func replayParts(_ text: String) -> [(at: Duration, data: String)] {
        struct Part: Decodable {
            let t: Int
            let d: String
        }
        return text.split(separator: "\n").compactMap { line in
            (try? JSONDecoder().decode(Part.self, from: Data(line.utf8))).map { (.milliseconds($0.t), $0.d) }
        }
    }

    /// `text` inside a synchronized update when `Redraw.syncFrames` is set.
    private func synchronized(_ text: String) -> String {
        redraw.syncFrames ? Self.beginSynchronizedUpdate + text + Self.endSynchronizedUpdate : text
    }

    /// How many of something `rate` a second are due at the `tick`th of `perSecond` frames a second.
    static func due(_ tick: Int, rate: Double, perSecond: Int) -> Int {
        let per = Double(max(perSecond, 1))
        return Int(Double(tick + 1) * rate / per) - Int(Double(tick) * rate / per)
    }

    /// A second client `wideClientColumns` wide attaches: every window widens to it, with a `%layout-change`
    /// each, and stays at least that wide whatever this client sends.
    mutating func attachWideClient() -> String {
        wideClientColumns = Self.wideClientColumns
        guard columns < Self.wideClientColumns else { return "" }
        resizes += 1
        return resizeWindows(to: Self.wideClientColumns)
    }
}
#endif
