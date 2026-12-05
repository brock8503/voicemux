import Foundation

enum TmuxFontSize: Equatable, Codable, Sendable {
    case systemDefault
    case points(Float32)
}

/// The single-value `@voicemux-*` settings. A nil field means the option was
/// unset or refused, so the app's own setting stands.
struct TmuxConfigScalars: Equatable, Codable, Sendable {
    var theme: TerminalTheme?
    var fontFamily: String?
    var fontSize: TmuxFontSize?
    var predictsTyping: Bool?
    var zoomMultipane: Bool?
    var hapticsBells: Bool?
    var hapticsKeys: Bool?
    var starterShortcuts: Bool?
}

/// A named action from `@voicemux-alias-<name>`: what it shows and what it does.
struct TmuxAlias: Equatable, Codable, Sendable {
    let name: String
    let label: String
    let symbol: String?
    let hint: String?
    let action: TmuxAliasAction
    /// The `send=` or `insert=` text as written, tokens and all.
    let sourceText: String
}

enum TmuxAliasAction: Equatable, Codable, Sendable {
    /// Sent to the focused pane.
    case send([AliasStep])
    /// Put in the composer's draft.
    case insert(String)
}

/// A dropdown of aliases from `@voicemux-menu-<name>`, which a toolbar, composer list or collection shows as one
/// item. Its entries are the aliases it names that are valid, with dividers only between them.
struct TmuxMenu: Equatable, Codable, Sendable {
    let name: String
    let label: String
    let symbol: String?
    let entries: [Entry]

    enum Entry: Equatable, Codable, Sendable {
        case alias(TmuxAlias)
        case divider
    }

    /// Entries show their symbols only when every one has a symbol; a mix shows text labels alone
    /// (`mixed-menu-icons`).
    var showsIcons: Bool {
        entries.allSatisfy { entry in
            if case .alias(let alias) = entry { alias.symbol != nil } else { true }
        }
    }
}

/// One item of a toolbar or composer list: a built-in key or an `@name` reference, either one relabelled.
enum TmuxListItem: Equatable, Codable, Sendable {
    case key(TerminalToolbarKey, label: String?)
    case reference(String, label: String?)
}

/// A palette collection from `@voicemux-collection-<id>`: a tab of the server's aliases.
struct TmuxCollection: Equatable, Codable, Sendable {
    static let maxTitleCharacters = 32

    let id: String
    /// Plain text to show wherever the collection appears: see `shownTitle(_:id:)`.
    let title: String
    let label: String?
    let items: [TmuxListItem]
}

extension TmuxCollection {
    /// A `title=` as shown: a line break or tab reads as a space, other control characters (U+0000 to U+001F,
    /// U+007F) are dropped, and it is capped at `maxTitleCharacters` characters as they are seen. A title
    /// with nothing left shows the collection's id.
    static func shownTitle(_ title: String, id: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in title.unicodeScalars {
            switch scalar.value {
            case 0x09, 0x0A, 0x0D: scalars.append(" ")
            case 0x00...0x1F, 0x7F: continue
            default: scalars.append(scalar)
            }
        }
        let shown = String(String(scalars).trimmingCharacters(in: .whitespaces).prefix(maxTitleCharacters))
        return shown.isEmpty ? id : shown
    }
}

enum TmuxInputSurfaceKind: Sendable {
    case toolbar, composer
}

/// What a server's `@voicemux-*` tmux options ask for, with the problems found
/// while reading them. The rules follow the tmux plugin's `lib/check.awk` and
/// both run `tests/vectors.json`.
struct TmuxVoiceMuxConfig: Equatable, Codable, Sendable {
    var schema: Int?
    var scalars: TmuxConfigScalars
    var appFormat: String?
    var problems: [TmuxConfigProblem]
    /// The valid aliases, by name.
    var aliases: [String: TmuxAlias] = [:]
    /// Each toolbar and composer list, by profile name. A profile whose whole value was refused (too
    /// long, or an unterminated quote) is not here at all: it is dropped like any bad option, and the next
    /// layer's list applies. A list that is defined and empty is one whose items were each refused.
    var toolbars: [String: [TmuxListItem]] = [:]
    var composers: [String: [TmuxListItem]] = [:]
    /// The valid menus, by name.
    var menus: [String: TmuxMenu] = [:]
    /// The server's palette collections, in option-name order.
    var collections: [TmuxCollection] = []
    /// Spelling words from `@voicemux-words`, each one kept.
    var words: [String] = []
    /// The words file `@voicemux-words-file` names, as written: `~/` is the home directory.
    var wordsFile: String?

    /// Whether a toolbar or composer list is kept for an app other than `default`, so the app in the focused pane
    /// matters.
    var usesPaneProfiles: Bool {
        (Array(toolbars.keys) + Array(composers.keys)).contains { $0 != InputSurfaceResolver.defaultProfile }
    }

    /// Whether the server sets anything for VoiceMux: an option read or refused. The schema the plugin writes on
    /// its own isn't a setting, unless it is newer than this app knows.
    var hasOptions: Bool {
        var withoutSchema = self
        withoutSchema.schema = nil
        return withoutSchema != .empty || isNewerSchema
    }

    static let supportedSchema = 1
    static let empty = TmuxVoiceMuxConfig(schema: nil, scalars: TmuxConfigScalars(), appFormat: nil, problems: [])

    static let maxValueBytes = 4096
    static let maxLabelCharacters = 16
    static let maxHintCharacters = 64
    static let maxListItems = 40

    /// The words a list uses for the toolbar's keys.
    static let builtInKeyNames: [String: TerminalToolbarKey] = [
        "ctrl": .control, "shift": .shift, "alt": .alt, "esc": .escape, "tab": .tab, "shift-tab": .shiftTab,
        "enter": .enter, "bs": .backspace, "del": .delete, "up": .arrowUp, "down": .arrowDown,
        "left": .arrowLeft, "right": .arrowRight, "home": .home, "end": .end, "pgup": .pageUp, "pgdn": .pageDown,
        "hist": .history,
    ]

    /// Whether the server sets any `@voicemux-toolbar-*` (or `-composer-*`) option, which replaces the
    /// device's own list for every profile.
    func definesAny(_ kind: TmuxInputSurfaceKind) -> Bool {
        switch kind {
        case .toolbar: !toolbars.isEmpty
        case .composer: !composers.isEmpty
        }
    }
    static let maxFontCharacters = 64
    static let fontSizeRange: ClosedRange<Int> = 5...24

    var isNewerSchema: Bool {
        (schema ?? 0) > Self.supportedSchema
    }

    private static let themes: [String: TerminalTheme] = [
        "ghostty": .ghosttyDefault, "mocha": .voicemuxDark, "latte": .voicemuxLight, "dracula": .dracula,
    ]
    private static let reservedNames: Set<String> = [
        "@voicemux-zoom-owner", "@voicemux-zoom-choice", "@voicemux-rev",
    ]
    private static let reservedPrefix = "@voicemux-state-"
    /// Option families: one option per `<name>`, `<profile>` or `<id>`, which must be a valid name, and at most
    /// `limit` of them, the rest by name past it refused.
    private enum Family: CaseIterable {
        case alias, menu, toolbar, composer, collection

        var prefix: String {
            switch self {
            case .alias: "@voicemux-alias-"
            case .menu: "@voicemux-menu-"
            case .toolbar: "@voicemux-toolbar-"
            case .composer: "@voicemux-composer-"
            case .collection: "@voicemux-collection-"
            }
        }

        var limit: Int? {
            switch self {
            case .alias: 200
            case .menu, .toolbar, .composer: 32
            case .collection: nil
            }
        }

        static func of(_ name: String) -> (Family, String)? {
            for family in allCases where name.hasPrefix(family.prefix) {
                return (family, String(name.dropFirst(family.prefix.count)))
            }
            return nil
        }
    }

    private enum Membership {
        case badName, excess, member
    }

    private static let aliasFields: Set<String> = ["label", "symbol", "hint", "send", "insert"]
    private static let menuFields: Set<String> = ["label", "symbol", "items"]
    static let maxMenuEntries = 12
    private static let collectionFields: Set<String> = ["title", "label", "symbol", "items"]

    private typealias Handler = @Sendable (String, inout TmuxVoiceMuxConfig) throws(Rejection) -> Void

    private struct Rejection: Error {
        let code: TmuxConfigProblemCode
        let message: String
    }

    private static func boolHandler(_ keyPath: any WritableKeyPath<TmuxConfigScalars, Bool?> & Sendable) -> Handler {
        { value, config throws(Rejection) in
            guard let parsed = TmuxConfigGrammar.bool(value) else {
                throw Rejection(
                    code: .invalidBool,
                    message: "\"\(value)\" is not one of: on off yes no true false 1 0."
                )
            }
            config.scalars[keyPath: keyPath] = parsed
        }
    }

    private static let handlers: [String: Handler] = [
        "@voicemux-theme": { value, config throws(Rejection) in
            guard let theme = themes[value] else {
                throw Rejection(code: .invalidEnum, message: "\"\(value)\" is not one of: ghostty mocha latte dracula.")
            }
            config.scalars.theme = theme
        },
        "@voicemux-font": { value, config throws(Rejection) in
            if value.isEmpty { throw Rejection(code: .missingField, message: "The font name is empty.") }
            if value.count > maxFontCharacters {
                throw Rejection(code: .tooLong, message: "The font name is over \(maxFontCharacters) characters.")
            }
            config.scalars.fontFamily = value
        },
        "@voicemux-font-size": { value, config throws(Rejection) in
            if value == "default" {
                config.scalars.fontSize = .systemDefault
                return
            }
            let digits = value.hasPrefix("-") ? value.dropFirst() : Substring(value)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let size = Double(value) else {
                throw Rejection(code: .badGrammar, message: "\"\(value)\" is not a whole number or \"default\".")
            }
            guard size >= Double(fontSizeRange.lowerBound), size <= Double(fontSizeRange.upperBound) else {
                throw Rejection(
                    code: .outOfRange,
                    message: "\(value) is not between \(fontSizeRange.lowerBound) and \(fontSizeRange.upperBound)."
                )
            }
            config.scalars.fontSize = .points(Float32(size))
        },
        "@voicemux-predict-typing": boolHandler(\.predictsTyping),
        "@voicemux-zoom-multipane": boolHandler(\.zoomMultipane),
        "@voicemux-haptics-bells": boolHandler(\.hapticsBells),
        "@voicemux-haptics-keys": boolHandler(\.hapticsKeys),
        "@voicemux-starter-shortcuts": boolHandler(\.starterShortcuts),
        TmuxWordList.fileOption: { value, config throws(Rejection) in
            if let problem = TmuxWordList.pathProblem(value) {
                throw Rejection(code: problem.code, message: problem.message)
            }
            config.wordsFile = value
        },
        "@voicemux-app-format": { value, config throws(Rejection) in
            if TmuxEscapeHatchPolicy.holds(value, "#(") {
                throw Rejection(code: .unsafeFormat, message: "#( runs a shell command.")
            }
            if TmuxEscapeHatchPolicy.expandsFormatTwice(value) {
                throw Rejection(code: .unsafeFormat, message: "The E: and T: modifiers are not allowed.")
            }
            // The pane query is one line per pane with tabs between fields.
            if TmuxConfigGrammar.hasControlCharacter(value) {
                throw Rejection(code: .unsafeFormat, message: "The format has a control character.")
            }
            config.appFormat = value
        },
    ]

    /// Reads `@voicemux-*` options by name. An option that is refused is
    /// dropped and reported; the rest still apply.
    static func parse(_ options: [String: String]) -> TmuxVoiceMuxConfig {
        var config = TmuxVoiceMuxConfig.empty
        // The schema decides how records treat unknown keys, so it comes first.
        if let schema = options["@voicemux-schema"] { readSchema(schema, into: &config) }
        let names = options.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.filter {
            $0.hasPrefix("@voicemux-") && !reservedNames.contains($0) && !$0.hasPrefix(reservedPrefix)
        }

        // Family members count in name order, as tmux sorts them, so the ones past a limit are the last.
        var membership: [String: Membership] = [:]
        var counts: [Family: Int] = [:]
        // "Defined" is a member within its family's limit, valid or not: a refused alias is still defined.
        var definedAliases: Set<String> = []
        var definedReferences: Set<String> = []
        for name in names {
            guard let (family, suffix) = Family.of(name) else { continue }
            guard TmuxConfigGrammar.isValidName(suffix) else {
                membership[name] = .badName
                continue
            }
            counts[family, default: 0] += 1
            if let limit = family.limit, counts[family, default: 0] > limit {
                membership[name] = .excess
                continue
            }
            membership[name] = .member
            if family == .alias { definedAliases.insert(suffix) }
            if family == .alias || family == .menu { definedReferences.insert(suffix) }
        }

        // Aliases before the menus that hold them, and both before the lists that refer to them.
        let rank: (String) -> Int = { name in
            switch Family.of(name)?.0 {
            case .alias: 0
            case .menu: 1
            default: 2
            }
        }
        let ordered = (0...2).flatMap { level in names.filter { rank($0) == level } }
        for name in ordered {
            guard let value = options[name], name != "@voicemux-schema" else { continue }
            if let (family, suffix) = Family.of(name) {
                switch membership[name] {
                case .badName:
                    config.problems.append(TmuxConfigProblem(
                        option: name,
                        code: .badGrammar,
                        message: "\"\(suffix)\" after \(family.prefix) must be lowercase letters, digits, - and _, up to 32."
                    ))
                    continue
                case .excess:
                    config.problems.append(TmuxConfigProblem(
                        option: name,
                        code: .tooMany,
                        message: "More than \(family.limit ?? 0) \(family.prefix)* options; this one is ignored."
                    ))
                    continue
                case .member, nil:
                    break
                }
                let tooLong = value.utf8.count > maxValueBytes
                if tooLong {
                    config.problems.append(
                        TmuxConfigProblem(option: name, code: .tooLong, message: "The value is over \(maxValueBytes) bytes.")
                    )
                }
                switch family {
                case .alias:
                    if !tooLong { config.readAlias(name: suffix, option: name, value: value) }
                case .toolbar:
                    if !tooLong,
                       let items = config.readList(option: name, value: value, defined: definedReferences) {
                        config.toolbars[suffix] = items
                    }
                case .composer:
                    if !tooLong,
                       let items = config.readList(option: name, value: value, defined: definedReferences) {
                        config.composers[suffix] = items
                    }
                case .collection:
                    if !tooLong { config.readCollection(id: suffix, option: name, value: value, defined: definedReferences) }
                case .menu:
                    if !tooLong { config.readMenu(name: suffix, option: name, value: value, definedAliases: definedAliases) }
                }
                continue
            }
            // The words are read one by one: several can be refused while the others are kept.
            if name == TmuxWordList.option {
                if value.utf8.count > maxValueBytes {
                    config.problems.append(
                        TmuxConfigProblem(option: name, code: .tooLong, message: "The value is over \(maxValueBytes) bytes.")
                    )
                    continue
                }
                let reading = TmuxWordList.read(value)
                config.words = reading.words
                config.problems += reading.problems.map {
                    TmuxConfigProblem(option: name, code: $0.code, message: $0.message)
                }
                continue
            }
            guard let handler = handlers[name] else {
                config.problems.append(
                    TmuxConfigProblem(option: name, code: .unknownOption, message: "Not a VoiceMux option.")
                )
                continue
            }
            if value.utf8.count > maxValueBytes {
                config.problems.append(
                    TmuxConfigProblem(option: name, code: .tooLong, message: "The value is over \(maxValueBytes) bytes.")
                )
                continue
            }
            do {
                try handler(value, &config)
            } catch {
                config.problems.append(TmuxConfigProblem(option: name, code: error.code, message: error.message))
            }
        }
        return config
    }

    // MARK: Aliases and lists

    /// An alias with any problem is dropped; every problem it has is reported.
    private mutating func readAlias(name: String, option: String, value: String) {
        func problem(_ code: TmuxConfigProblemCode, _ message: String) {
            problems.append(TmuxConfigProblem(option: option, code: code, message: message))
        }
        let record: [String: String]
        do {
            record = try Self.record(value, fields: Self.aliasFields, ignoresUnknownFields: isNewerSchema)
        } catch {
            problem(.badGrammar, error.message)
            return
        }
        let before = problems.count
        let label = record["label"] ?? ""
        if label.isEmpty {
            problem(.missingField, "label= is required.")
        } else if let message = Self.labelProblem(label, what: "label", max: Self.maxLabelCharacters) {
            problem(message.code, message.text)
        }
        let actions = ["send", "insert"].filter { record[$0] != nil }
        if actions.count != 1 { problem(.missingField, "Needs exactly one of send= or insert=.") }
        if let hint = record["hint"], let message = Self.labelProblem(hint, what: "hint", max: Self.maxHintCharacters) {
            problem(message.code, message.text)
        }
        var action: TmuxAliasAction?
        if let send = record["send"] {
            do {
                action = .send(try TmuxKeyTokens.parse(send))
            } catch {
                problem(.badGrammar, "send=: \(error.message)")
            }
        }
        if let insert = record["insert"] {
            do {
                action = .insert(try TmuxKeyTokens.insertText(insert))
            } catch {
                problem(.badGrammar, "insert=: \(error.message)")
            }
        }
        guard problems.count == before, let action else { return }
        let symbol = record["symbol"].flatMap { $0.isEmpty ? nil : $0 }
        aliases[name] = TmuxAlias(
            name: name,
            label: label,
            symbol: symbol,
            hint: record["hint"],
            action: action,
            sourceText: record["send"] ?? record["insert"] ?? ""
        )
    }

    /// A menu that shares its name with an alias is refused for the clash alone. A menu with a problem of its own
    /// (its record, its label, no items) is dropped. Past 12 entries the rest are refused; an entry that is not
    /// `-` or `@alias` is reported and left out, and so, quietly, is an alias that is defined but refused. A mix of
    /// entries with and without a symbol is reported, and the menu shows without icons. A menu left with no alias
    /// is not shown.
    private mutating func readMenu(name: String, option: String, value: String, definedAliases: Set<String>) {
        func problem(_ code: TmuxConfigProblemCode, _ message: String) {
            problems.append(TmuxConfigProblem(option: option, code: code, message: message))
        }
        if definedAliases.contains(name) {
            problem(.nameClash, "@\(name) is also an alias; the menu is ignored.")
            return
        }
        let record: [String: String]
        do {
            record = try Self.record(value, fields: Self.menuFields, ignoresUnknownFields: isNewerSchema)
        } catch {
            problem(.badGrammar, error.message)
            return
        }
        var isValid = true
        let label = record["label"] ?? ""
        if label.isEmpty {
            problem(.missingField, "label= is required.")
            isValid = false
        } else if let message = Self.labelProblem(label, what: "label", max: Self.maxLabelCharacters) {
            problem(message.code, message.text)
            isValid = false
        }
        var words = (record["items"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
        guard !words.isEmpty else {
            problem(.missingField, "items= needs at least one @alias.")
            return
        }
        if words.count > Self.maxMenuEntries {
            problem(.tooMany, "\(words.count) entries; a menu holds up to \(Self.maxMenuEntries).")
            words = Array(words.prefix(Self.maxMenuEntries))
        }
        var entries: [TmuxMenu.Entry] = []
        for word in words {
            if word == "-" {
                // A divider only between aliases: never first, and never two in a row.
                if let last = entries.last, last != .divider { entries.append(.divider) }
                continue
            }
            let reference = String(word.dropFirst())
            guard word.hasPrefix("@"), TmuxConfigGrammar.isValidName(reference) else {
                problem(.badGrammar, "\"\(word)\" is not @name or -.")
                continue
            }
            guard definedAliases.contains(reference) else {
                problem(.unknownReference, "@\(reference) is not defined as an alias.")
                continue
            }
            if let alias = aliases[reference] { entries.append(.alias(alias)) }
        }
        if entries.last == .divider { entries.removeLast() }
        let symbols = entries.compactMap { entry -> Bool? in
            if case .alias(let alias) = entry { alias.symbol != nil } else { nil }
        }
        if symbols.contains(true), symbols.contains(false) {
            problem(.mixedMenuIcons, "Some entries have a symbol and some do not, so none are shown.")
        }
        guard isValid, !symbols.isEmpty else { return }
        menus[name] = TmuxMenu(
            name: name, label: label, symbol: record["symbol"].flatMap { $0.isEmpty ? nil : $0 }, entries: entries
        )
    }

    /// The items of a toolbar or composer list. An item with a problem is reported and left out, and so, quietly,
    /// is a reference to an alias or a menu that is defined but refused.
    /// Nil when the whole value is refused.
    private mutating func readList(option: String, value: String, defined: Set<String>) -> [TmuxListItem]? {
        func problem(_ code: TmuxConfigProblemCode, _ message: String) {
            problems.append(TmuxConfigProblem(option: option, code: code, message: message))
        }
        var words: [String]
        do {
            words = try TmuxConfigGrammar.words(value)
        } catch {
            problem(.badGrammar, "Unterminated double quote.")
            return nil
        }
        if words.count > Self.maxListItems {
            problem(.tooMany, "\(words.count) items; a list holds up to \(Self.maxListItems).")
            words = Array(words.prefix(Self.maxListItems))
        }
        var items: [TmuxListItem] = []
        for word in words {
            let base: String
            var label: String?
            var usable = true
            if let eq = word.firstIndex(of: "=") {
                base = String(word[..<eq])
                let text = String(word[word.index(after: eq)...])
                if text.isEmpty {
                    problem(.missingField, "\"\(word)\" has an empty label.")
                    usable = false
                } else if let message = Self.labelProblem(text, what: "label", max: Self.maxLabelCharacters) {
                    problem(message.code, message.text)
                    usable = false
                }
                label = text
            } else {
                base = word
            }
            if let key = Self.builtInKeyNames[base] {
                if usable { items.append(.key(key, label: label)) }
                continue
            }
            guard base.hasPrefix("@") else {
                problem(.invalidEnum, "\"\(base)\" is not a key (\(Self.builtInKeyNames.keys.sorted().joined(separator: " "))) or @name.")
                continue
            }
            let reference = String(base.dropFirst())
            guard TmuxConfigGrammar.isValidName(reference) else {
                problem(.badGrammar, "\"\(base)\" is not @name.")
                continue
            }
            guard defined.contains(reference) else {
                problem(.unknownReference, "@\(reference) is not defined as an alias or a menu.")
                continue
            }
            if usable, aliases[reference] != nil || menus[reference] != nil {
                items.append(.reference(reference, label: label))
            }
        }
        return items
    }

    /// A collection needs a title and at least one item; an optional label follows the label rules. Each item is
    /// an `@name` reference, at most 40 of them. A collection with a problem of its own is dropped; an item with
    /// one is reported and left out, and so, quietly, is a reference to a refused alias or menu.
    private mutating func readCollection(id: String, option: String, value: String, defined: Set<String>) {
        func problem(_ code: TmuxConfigProblemCode, _ message: String) {
            problems.append(TmuxConfigProblem(option: option, code: code, message: message))
        }
        let record: [String: String]
        do {
            record = try Self.record(value, fields: Self.collectionFields, ignoresUnknownFields: isNewerSchema)
        } catch {
            problem(.badGrammar, error.message)
            return
        }
        var isValid = true
        let title = record["title"] ?? ""
        if title.isEmpty {
            problem(.missingField, "title= is required.")
            isValid = false
        }
        let label = record["label"].flatMap { $0.isEmpty ? nil : $0 }
        if let label, let message = Self.labelProblem(label, what: "label", max: Self.maxLabelCharacters) {
            problem(message.code, message.text)
            isValid = false
        }
        var names = (record["items"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
        guard !names.isEmpty else {
            problem(.missingField, "items= needs at least one @name.")
            return
        }
        if names.count > Self.maxListItems {
            problem(.tooMany, "\(names.count) items; a collection holds up to \(Self.maxListItems).")
            names = Array(names.prefix(Self.maxListItems))
        }
        var items: [TmuxListItem] = []
        for item in names {
            let reference = String(item.dropFirst())
            guard item.hasPrefix("@"), TmuxConfigGrammar.isValidName(reference) else {
                problem(.badGrammar, "\"\(item)\" is not @name.")
                continue
            }
            guard defined.contains(reference) else {
                problem(.unknownReference, "@\(reference) is not defined as an alias or a menu.")
                continue
            }
            if aliases[reference] != nil || menus[reference] != nil { items.append(.reference(reference, label: nil)) }
        }
        guard isValid else { return }
        collections.append(TmuxCollection(id: id, title: TmuxCollection.shownTitle(title, id: id), label: label, items: items))
    }

    private struct LabelProblem {
        let code: TmuxConfigProblemCode
        let text: String
    }

    /// A label or hint may not hold a control character (U+0001 to U+001F, U+007F), and its length counts
    /// characters as they are seen.
    private static func labelProblem(_ text: String, what: String, max: Int) -> LabelProblem? {
        if TmuxConfigGrammar.hasControlCharacter(text) {
            return LabelProblem(code: .badGrammar, text: "The \(what) has a control character.")
        }
        if text.count > max {
            return LabelProblem(code: .tooLong, text: "The \(what) \"\(text)\" is over \(max) characters.")
        }
        return nil
    }

    private struct RecordError: Error {
        let message: String
    }

    /// A record of `fields`. An unknown key is an error, unless a newer schema may have added it; a word
    /// without `=`, an empty key and a repeated key always are.
    private static func record(
        _ value: String,
        fields: Set<String>,
        ignoresUnknownFields: Bool
    ) throws(RecordError) -> [String: String] {
        let words: [String]
        do {
            words = try TmuxConfigGrammar.words(value)
        } catch {
            throw RecordError(message: "Unterminated double quote.")
        }
        var record: [String: String] = [:]
        for word in words {
            guard let eq = word.firstIndex(of: "="), eq != word.startIndex else {
                throw RecordError(message: "\"\(word)\" is not key=value.")
            }
            let key = String(word[..<eq])
            guard fields.contains(key) else {
                if ignoresUnknownFields { continue }
                throw RecordError(message: "Unknown field \"\(key)\"; expected one of: \(fields.sorted().joined(separator: " ")).")
            }
            if record[key] != nil { throw RecordError(message: "The field \"\(key)\" is given twice.") }
            record[key] = String(word[word.index(after: eq)...])
        }
        return record
    }

    /// All digits is a schema number; anything else is ignored.
    private static func readSchema(_ value: String, into config: inout TmuxVoiceMuxConfig) {
        guard !value.isEmpty, value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return }
        let number = Int(value) ?? Int.max
        config.schema = number
        if number > supportedSchema {
            config.problems.append(
                TmuxConfigProblem(
                    option: "@voicemux-schema",
                    code: .newerSchema,
                    message: "Config format \(value) is newer than this app understands (\(supportedSchema)). Update the app."
                )
            )
        }
    }
}

private extension TmuxKeyTokenError {
    var message: String {
        switch self {
        case .unknownToken("}"): "\"}\" without an opening \"{\"; write }} for a literal brace."
        case .unknownToken(let token): "Unknown key {\(token)}."
        case .unterminated: "\"{\" without a closing \"}\"; write {{ for a literal brace."
        }
    }
}
