import Foundation

/// `scroll_terminal`: where the agent's scroll takes the focused pane's viewport, counted in rows above its bottom.
enum AgentScroll {
    static let name = "scroll_terminal"

    enum Direction: String, CaseIterable {
        case upward = "up", downward = "down", bottom
    }

    static let pageRange = 1...20

    /// The rows the user sees: `visibleHeight` points of the pane on screen in cells `cellHeight` tall. Not the pane's
    /// tmux height, which counts the tall grid, about twice the screen. Nil without a size.
    static func shownRows(visibleHeight: Double, cellHeight: Double) -> Int? {
        guard cellHeight > 0, visibleHeight > 0 else { return nil }
        return Int(visibleHeight / cellHeight)
    }

    /// A page: the rows shown less two, so a line or two of the last page stays in view.
    static func pageRows(paneRows: Int) -> UInt64 {
        UInt64(max(1, paneRows - 2))
    }

    /// Where `direction` by `pages` takes a viewport `current` rows above the bottom. Up isn't capped here: the
    /// surface stops at the history's top.
    static func target(from current: UInt64, direction: Direction, pages: Int, pageRows: UInt64) -> UInt64 {
        let rows = UInt64(max(0, pages)) * pageRows
        switch direction {
        case .upward: return current + rows
        case .downward: return current > rows ? current - rows : 0
        case .bottom: return 0
        }
    }

    /// The newest of `rows` (the pane's screen rows as tmux holds them, oldest first, its last the screen's bottom)
    /// that contains `text`, case and accents ignored, or text tmux wrapped from one row onto the next; and how far
    /// above the bottom to scroll to show its first row about mid-page.
    static func find(_ text: String, in rows: [String], pageRows: UInt64) -> (rowsAboveBottom: UInt64, line: String)? {
        let needle = text.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return nil }
        let matches = { (row: String) in
            row.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        for index in rows.indices.reversed() {
            let joined = index + 1 < rows.count ? rows[index] + rows[index + 1] : rows[index]
            guard let line = matches(rows[index]) ? rows[index] : matches(joined) ? joined : nil else { continue }
            let below = UInt64(rows.count - 1 - index)
            let half = pageRows / 2
            return (below > half ? below - half : 0, line)
        }
        return nil
    }

    /// The rows the find searches: the last `lines` of history and the whole screen, a row per screen row as the
    /// viewport counts them, wrapped lines unjoined and the blank rows under the prompt kept.
    static func captureCommand(pane: String, lines: Int) -> String {
        "capture-pane -p -t \(pane) -S -\(lines)"
    }

    /// The pane's history rows and screen height, "history height", to count the rows the capture sent.
    static func sizeCommand(pane: String) -> String {
        "display-message -p -t \(pane) '#{history_size} #{pane_height}'"
    }

    /// `capture`'s rows (`captureCommand`), as many as `size` (`sizeCommand`) says tmux sent: the reply may end on
    /// its last row's line break or not, and a blank last row is one either way. Without a size that fits, the rows
    /// as sent, less the reply's last line break.
    static func screenRows(capture: String, size: String, lines: Int) -> [String] {
        var rows = capture.components(separatedBy: "\n")
        let parts = size.split(separator: " ").compactMap { Int($0) }
        if parts.count == 2, rows.count == min(parts[0], lines) + parts[1] { return rows }
        if rows.last == "" { rows.removeLast() }
        return rows
    }

    static let definition = VoiceMuxToolDefinition(
        name: name,
        description: "Scrolls the user's view of the focused pane through its earlier output, as their finger "
            + "would: up or down by pages, or back to the bottom. With find, scrolls to the newest line in the "
            + "pane's recent output (its last 500 lines) containing that text. Returns ok, at_bottom, "
            + "rows_above_bottom and the found line. Use when the user wants to SEE earlier output; read_pane only "
            + "reads it for you. A full-screen app (an editor, a pager) can't be scrolled this way: send its own keys "
            + "instead.",
        tier: .navigate,
        parameters: .object(
            properties: [
                "direction": .string(
                    description: "up, down or bottom. Default up.", enumValues: Direction.allCases.map(\.rawValue)
                ),
                "pages": .integer(description: "How many pages to move. Default 1.", minimum: 1, maximum: 20),
                "find": .string(description: "Text to scroll to, instead of a direction."),
                "pane": .string(description: "Pane id such as %3. Defaults to the focused pane.")
            ],
            required: []
        ),
        needsTerminal: true,
        handler: { args, control in
            guard let scroller = control as? AgentScrolling else {
                throw AgentControlError.failed("Scrolling isn't available here.")
            }
            let request = try Request(args)
            return try await scroller.scrollTerminal(request).output
        }
    )

    struct Request: Equatable {
        var direction: Direction
        var pages: Int
        var find: String?
        var pane: String?

        init(direction: Direction = .upward, pages: Int = 1, find: String? = nil, pane: String? = nil) {
            self.direction = direction
            self.pages = pages
            self.find = find
            self.pane = pane
        }

        init(_ args: AgentToolArguments) throws {
            let raw = try args.stringIfPresent("direction")?.lowercased() ?? Direction.upward.rawValue
            guard let direction = Direction(rawValue: raw) else {
                throw AgentToolArgumentError.invalid("direction", message: "direction must be up, down or bottom.")
            }
            let find = try args.stringIfPresent("find").flatMap { $0.isEmpty ? nil : $0 }
            self.init(
                direction: direction,
                pages: try args.int("pages", default: 1, in: AgentScroll.pageRange),
                find: find,
                pane: try args.stringIfPresent("pane")
            )
        }
    }

    struct Result: Equatable {
        var pane: String
        var rowsAboveBottom: UInt64
        var foundLine: String?

        var output: AgentToolOutput {
            var object: [String: JSONValue] = [
                "ok": .bool(true), "pane": .string(pane),
                "at_bottom": .bool(rowsAboveBottom == 0), "rows_above_bottom": .number(Double(rowsAboveBottom))
            ]
            if let foundLine { object["found_line"] = .string(foundLine) }
            return AgentToolOutput(object)
        }
    }
}

/// What `scroll_terminal` needs of the app: the live control has it, the UI tests' recording control doesn't.
@MainActor protocol AgentScrolling {
    func scrollTerminal(_ request: AgentScroll.Request) async throws -> AgentScroll.Result
}
