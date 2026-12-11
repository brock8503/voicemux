import Foundation

/// A key as tmux names it in its key tables (`C-a`, `M-x`, `Up`, `F1`, `"`), in one canonical form so a name from
/// `list-keys` and a key the app's input produced compare equal: the modifiers are a set, printed `C-`, `M-`, `S-` in
/// that order, and names tmux reads as the same key (`C-m` and `Enter`, `^A` and `C-a`, `PgUp` and `PPage`) are one.
/// Keys the app can't type, such as tmux's mouse and wheel keys, have no `TmuxKey`.
struct TmuxKey: Hashable, Sendable, CustomStringConvertible {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let control = Modifiers(rawValue: 1)
        static let meta = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
    }

    let modifiers: Modifiers
    /// One character, or one of `names`.
    let base: String

    /// The named keys, as tmux prints them.
    static let names = [
        "Up", "Down", "Left", "Right", "Home", "End", "PPage", "NPage", "IC", "DC",
        "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
        "Enter", "Tab", "BTab", "Escape", "BSpace", "Space",
    ]

    /// Other names tmux reads for a named key.
    private static let aliases = [
        "PageUp": "PPage", "PgUp": "PPage", "PageDown": "NPage", "PgDn": "NPage",
        "Insert": "IC", "Delete": "DC", "Esc": "Escape",
    ]

    init(modifiers: Modifiers, base: String) {
        var modifiers = modifiers
        var base = base
        if base == " " { base = "Space" }
        if modifiers.contains(.control), base.count == 1 {
            switch base {
            case "m", "M": modifiers.remove(.control); base = "Enter"
            case "i", "I": modifiers.remove(.control); base = "Tab"
            case "[": modifiers.remove(.control); base = "Escape"
            case "?": modifiers.remove(.control); base = "BSpace"
            case "@": base = "Space"
            default: base = base.lowercased()
            }
        }
        if modifiers.contains(.shift), base == "Tab" {
            modifiers.remove(.shift)
            base = "BTab"
        }
        if modifiers.contains(.shift), base.count == 1, !modifiers.contains(.control) {
            // A shifted character is its capital, as the keyboard types it.
            modifiers.remove(.shift)
            base = base.uppercased()
        }
        self.modifiers = modifiers
        self.base = base
    }

    /// The key a `list-keys` key name or a `prefix` option value names; nil for `None` and for keys the app can't type.
    init?(tmuxName name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count == 2, name.first == "^" {
            self.init(modifiers: .control, base: String(name.dropFirst()))
            return
        }
        var modifiers: Modifiers = []
        var rest = Substring(name)
        while rest.count > 2, rest.dropFirst().first == "-" {
            switch rest.first {
            case "C", "c": modifiers.insert(.control)
            case "M", "m": modifiers.insert(.meta)
            case "S", "s": modifiers.insert(.shift)
            default: return nil
            }
            rest = rest.dropFirst(2)
        }
        if rest.count == 1 {
            self.init(modifiers: modifiers, base: String(rest))
            return
        }
        let word = Self.aliases.first { $0.key.caseInsensitiveCompare(rest) == .orderedSame }?.value
            ?? Self.names.first { $0.caseInsensitiveCompare(rest) == .orderedSame }
        guard let word else { return nil }
        self.init(modifiers: modifiers, base: word)
    }

    /// The one key `text` is as the app's input sends it: a character, a control character, or either after Escape
    /// for Meta. Nil for more than one key, or none.
    init?(inputText text: String) {
        let scalars = Array(text.unicodeScalars)
        if scalars.count > 1, scalars[0] == "\u{1B}" {
            var rest = String.UnicodeScalarView()
            rest.append(contentsOf: scalars.dropFirst())
            guard let key = TmuxKey(inputText: String(rest)), !key.modifiers.contains(.meta) else { return nil }
            self.init(modifiers: key.modifiers.union(.meta), base: key.base)
            return
        }
        guard text.count == 1, let first = scalars.first else { return nil }
        if scalars.count == 1, let key = Self.controlKey(first) {
            self = key
            return
        }
        self.init(modifiers: [], base: text)
    }

    /// The key a control character is as typed; nil for any other character.
    private static func controlKey(_ scalar: Unicode.Scalar) -> TmuxKey? {
        switch scalar.value {
        case 0x00: TmuxKey(modifiers: .control, base: "Space")
        case 0x09: TmuxKey(modifiers: [], base: "Tab")
        case 0x0D: TmuxKey(modifiers: [], base: "Enter")
        case 0x1B: TmuxKey(modifiers: [], base: "Escape")
        case 0x7F: TmuxKey(modifiers: [], base: "BSpace")
        case 0x01...0x1A: TmuxKey(modifiers: .control, base: String(UnicodeScalar(scalar.value + 0x60)!))
        case 0x1C...0x1F: TmuxKey(modifiers: .control, base: String(UnicodeScalar(scalar.value + 0x40)!))
        default: nil
        }
    }

    /// The key a key press is, for the keys that come as key events; nil for a release, or a key with no tmux name.
    init?(keyEvent event: GhosttySurfaceKeyEvent) {
        guard event.action != .release, let name = Self.keyCodeNames[event.keyCode] else { return nil }
        var modifiers: Modifiers = []
        if event.mods.contains(.ctrl) { modifiers.insert(.control) }
        if event.mods.contains(.alt) { modifiers.insert(.meta) }
        if event.mods.contains(.shift) { modifiers.insert(.shift) }
        self.init(modifiers: modifiers, base: name)
    }

    private static let keyCodeNames: [GhosttySurfaceKeyEvent.KeyCode: String] = {
        var names: [GhosttySurfaceKeyEvent.KeyCode: String] = [
            .enter: "Enter", .tab: "Tab", .escape: "Escape", .backspace: "BSpace", .delete: "DC", .insert: "IC",
            .arrowUp: "Up", .arrowDown: "Down", .arrowLeft: "Left", .arrowRight: "Right",
            .home: "Home", .end: "End", .pageUp: "PPage", .pageDown: "NPage", .space: "Space",
        ]
        for (index, code) in GhosttySurfaceKeyEvent.KeyCode.functionKeys.enumerated() {
            names[code] = "F\(index + 1)"
        }
        return names
    }()

    var description: String {
        var name = ""
        if modifiers.contains(.control) { name += "C-" }
        if modifiers.contains(.meta) { name += "M-" }
        if modifiers.contains(.shift) { name += "S-" }
        return name + base
    }

    /// The bytes the app sends a pane for this key, as `send-prefix` sends them; nil for a key only a key event
    /// carries, such as an arrow or a function key.
    var inputText: String? {
        guard !modifiers.contains(.shift) else { return nil }
        let plain: String
        switch base {
        case "Space": plain = modifiers.contains(.control) ? "\u{0}" : " "
        case "Enter": plain = "\r"
        case "Tab": plain = "\t"
        case "Escape": plain = "\u{1B}"
        case "BSpace": plain = "\u{7F}"
        case _ where base.count == 1:
            if modifiers.contains(.control) {
                guard let control = GhosttyModifierState.controlText(for: base) else { return nil }
                plain = control
            } else {
                plain = base
            }
        default:
            return nil
        }
        if modifiers.contains(.control), base != "Space", base.count != 1 { return nil }
        return modifiers.contains(.meta) ? "\u{1B}" + plain : plain
    }
}

/// One binding of tmux's prefix table.
struct TmuxKeyBinding: Equatable, Sendable {
    let key: TmuxKey
    /// `bind-key -r`: within `repeat-time` the key runs again without the prefix.
    let repeats: Bool
    /// The binding's command list, one tmux command each, as `list-keys` printed them.
    let commands: [String]
}

/// The server's prefix keys (`prefix` and `prefix2`) and its prefix table (`list-keys -T prefix`), read at attach.
struct TmuxPrefixKeyTable: Equatable, Sendable {
    static let prefixCommand = "show-options -gv prefix"
    static let prefix2Command = "show-options -gv prefix2"
    static let repeatTimeCommand = "show-options -gv repeat-time"
    static let listKeysCommand = "list-keys -T prefix"
    /// tmux's default `repeat-time`, in seconds.
    static let defaultRepeatTime: TimeInterval = 0.5

    var prefixes: [TmuxKey]
    var bindings: [TmuxKey: TmuxKeyBinding]
    /// Seconds a repeatable binding waits for its key again.
    var repeatTime: TimeInterval
    /// Bindings in the table for keys the app can't type, such as the mouse's.
    var skippedCount: Int

    func binding(for key: TmuxKey) -> TmuxKeyBinding? {
        bindings[key]
    }

    func isPrefix(_ key: TmuxKey) -> Bool {
        prefixes.contains(key)
    }

    /// The table from the replies to the four read commands.
    static func parse(prefix: String, prefix2: String, repeatTime: String, listKeys: String) -> TmuxPrefixKeyTable {
        var prefixes: [TmuxKey] = []
        for name in [prefix, prefix2] {
            if let key = TmuxKey(tmuxName: name), !prefixes.contains(key) { prefixes.append(key) }
        }
        let milliseconds = Int(repeatTime.trimmingCharacters(in: .whitespacesAndNewlines))
        var bindings: [TmuxKey: TmuxKeyBinding] = [:]
        var skipped = 0
        for line in listKeys.split(whereSeparator: \.isNewline) {
            switch parseLine(String(line)) {
            case .binding(let binding): bindings[binding.key] = binding
            case .untypeable: skipped += 1
            case .ignored: break
            }
        }
        return TmuxPrefixKeyTable(
            prefixes: prefixes,
            bindings: bindings,
            repeatTime: milliseconds.map { TimeInterval($0) / 1000 } ?? defaultRepeatTime,
            skippedCount: skipped
        )
    }

    private enum Line {
        case binding(TmuxKeyBinding)
        case untypeable
        case ignored
    }

    /// One `list-keys` line: `bind-key [-r] -T prefix KEY COMMAND [\; COMMAND]...`.
    private static func parseLine(_ line: String) -> Line {
        let tokens = TmuxLineTokens.tokens(line)
        guard tokens.first?.value == "bind-key" || tokens.first?.value == "bind" else { return .ignored }
        guard let flags = readFlags(tokens) else { return .ignored }
        let index = flags.next
        guard flags.table == "prefix", index < tokens.count else { return .ignored }
        guard let key = TmuxKey(tmuxName: tokens[index].value) else { return .untypeable }
        let commands = commands(in: line, from: tokens[(index + 1)...])
        guard !commands.isEmpty else { return .ignored }
        return .binding(TmuxKeyBinding(key: key, repeats: flags.repeats, commands: commands))
    }

    /// A binding's flags, read from after `bind-key`.
    private struct Flags {
        /// The index of the first token after them: the key.
        var next = 1
        var repeats = false
        var table: String?
    }

    /// The flags at the start of a binding's tokens; nil when a flag's argument is missing.
    private static func readFlags(_ tokens: [TmuxLineTokens.Token]) -> Flags? {
        var read = Flags()
        while read.next < tokens.count, tokens[read.next].value.hasPrefix("-"), tokens[read.next].value.count > 1 {
            let flags = tokens[read.next].value.dropFirst()
            read.next += 1
            if flags.contains("r") { read.repeats = true }
            if flags.last == "T" || flags.last == "N" {
                guard read.next < tokens.count else { return nil }
                if flags.last == "T" { read.table = tokens[read.next].value }
                read.next += 1
            }
        }
        return read
    }

    /// The commands of a binding, as written: its tokens after the key, split at each `\;`.
    private static func commands(in line: String, from tokens: ArraySlice<TmuxLineTokens.Token>) -> [String] {
        var commands: [String] = []
        var first: TmuxLineTokens.Token?
        var last: TmuxLineTokens.Token?
        func close() {
            if let first, let last {
                commands.append(String(line[first.range.lowerBound..<last.range.upperBound]))
            }
            first = nil
            last = nil
        }
        for token in tokens {
            if token.raw == "\\;" || token.raw == ";" {
                close()
                continue
            }
            if first == nil { first = token }
            last = token
        }
        close()
        return commands
    }
}

/// A line split into words as tmux's parser splits them, each with its text as written and as tmux reads it.
enum TmuxLineTokens {
    struct Token {
        let range: Range<String.Index>
        let raw: Substring
        /// With quotes removed and backslash escapes read.
        let value: String
    }

    static func tokens(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var index = line.startIndex
        while index < line.endIndex {
            while index < line.endIndex, line[index] == " " || line[index] == "\t" {
                index = line.index(after: index)
            }
            guard index < line.endIndex else { break }
            let token = word(in: line, from: index)
            tokens.append(token)
            index = token.range.upperBound
        }
        return tokens
    }

    /// The word starting at `start`: up to a space or tab outside quotes, or the line's end.
    private static func word(in line: String, from start: String.Index) -> Token {
        var index = start
        var value = ""
        var quote: Character?
        while index < line.endIndex {
            let character = line[index]
            if quote == nil, character == " " || character == "\t" { break }
            index = line.index(after: index)
            switch (quote, character) {
            case (.some("'"), "'"), (.some("\""), "\""):
                quote = nil
            case (.some("'"), _):
                value.append(character)
            case (_, "\\"):
                guard index < line.endIndex else { break }
                value.append(line[index])
                index = line.index(after: index)
            case (.none, "'"), (.none, "\""):
                quote = character
            default:
                value.append(character)
            }
        }
        return Token(range: start..<index, raw: line[start..<index], value: value)
    }
}
