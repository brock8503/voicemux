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
