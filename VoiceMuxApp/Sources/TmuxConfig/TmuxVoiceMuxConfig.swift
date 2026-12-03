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

/// What a server's `@voicemux-*` tmux options ask for, with the problems found
/// while reading them. The rules follow the tmux plugin's `lib/check.awk` and
/// both run `tests/vectors.json`.
struct TmuxVoiceMuxConfig: Equatable, Codable, Sendable {
    var schema: Int?
    var scalars: TmuxConfigScalars
    var appFormat: String?
    var problems: [TmuxConfigProblem]

    static let supportedSchema = 1
    static let empty = TmuxVoiceMuxConfig(schema: nil, scalars: TmuxConfigScalars(), appFormat: nil, problems: [])

    static let maxValueBytes = 4096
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
    /// Families a later task parses. They are accepted without a problem until then.
    private static let familyPrefixes = [
        "@voicemux-alias-", "@voicemux-menu-", "@voicemux-toolbar-", "@voicemux-composer-", "@voicemux-collection-",
    ]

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
        "@voicemux-app-format": { value, config throws(Rejection) in
            if TmuxEscapeHatchPolicy.holds(value, "#(") {
                throw Rejection(code: .unsafeFormat, message: "#( runs a shell command.")
            }
            if TmuxEscapeHatchPolicy.expandsFormatTwice(value) {
                throw Rejection(code: .unsafeFormat, message: "The E: and T: modifiers are not allowed.")
            }
            config.appFormat = value
        },
    ]

    /// Reads `@voicemux-*` options by name. An option that is refused is
    /// dropped and reported; the rest still apply.
    static func parse(_ options: [String: String]) -> TmuxVoiceMuxConfig {
        var config = TmuxVoiceMuxConfig.empty
        for name in options.keys.sorted() {
            guard name.hasPrefix("@voicemux-"), !reservedNames.contains(name), !name.hasPrefix(reservedPrefix),
                  let value = options[name] else { continue }
            if name == "@voicemux-schema" {
                readSchema(value, into: &config)
                continue
            }
            guard let handler = handlers[name] else {
                if !familyPrefixes.contains(where: name.hasPrefix) {
                    config.problems.append(
                        TmuxConfigProblem(option: name, code: .unknownOption, message: "Not a VoiceMux option.")
                    )
                }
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
