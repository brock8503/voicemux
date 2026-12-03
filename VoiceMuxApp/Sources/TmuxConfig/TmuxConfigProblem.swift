import Foundation

/// Why a `@voicemux-*` option was refused or trimmed. The raw values are shared
/// with the tmux plugin's validator and its `tests/vectors.json`.
enum TmuxConfigProblemCode: String, Codable, CaseIterable, Sendable {
    case unknownOption = "unknown-option"
    case invalidBool = "invalid-bool"
    case invalidEnum = "invalid-enum"
    case outOfRange = "out-of-range"
    case tooLong = "too-long"
    case badGrammar = "bad-grammar"
    case missingField = "missing-field"
    case unknownReference = "unknown-reference"
    case nameClash = "name-clash"
    case tooMany = "too-many"
    case unsafeFormat = "unsafe-format"
    case newerSchema = "newer-schema"
    case mixedMenuIcons = "mixed-menu-icons"
}

/// One problem found in one option, with a message written for the person who
/// owns the tmux config.
struct TmuxConfigProblem: Equatable, Codable, Sendable {
    let option: String
    let code: TmuxConfigProblemCode
    let message: String
}
