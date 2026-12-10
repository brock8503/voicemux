import UIKit

/// What the Voice step reads of a pasteboard. `UIPasteboard` is one; tests and the UI-test fake are others.
@MainActor protocol VoiceSetupPasteboard: AnyObject {
    /// Changes whenever anything is copied. Reading it asks nothing of the user.
    var changeCount: Int { get }
    /// Whether it holds text. Reading it asks nothing of the user either.
    var hasStrings: Bool { get }
    /// The text. Reading another app's makes iOS ask the user to allow the paste.
    var string: String? { get }
}

extension UIPasteboard: VoiceSetupPasteboard {}

/// When the Voice step takes an Agent ID from the clipboard: as the user comes back from ElevenLabs, where they
/// copied it. Reading another app's text makes iOS ask "Allow Paste", so the text is read only when something new
/// was copied while the app was away and the field is still empty: at most one prompt per trip. Only an Agent ID
/// is taken; anything else is dropped, never shown or logged.
struct VoiceSetupClipboard: Equatable {
    enum Outcome: String, Equatable {
        /// Nothing read: the app hadn't left, the field has an ID, or nothing new was copied.
        case notRead
        /// Read, and it held an Agent ID.
        case found
        /// Read, and it held something else, now dropped.
        case notAnID
    }

    /// Agent IDs are short; a longer string is something else.
    static let maximumLength = 128

    /// The pasteboard's change count when the app went to the background; nil while it hasn't since the last return.
    private(set) var changeCountWhenLeft: Int?

    /// The app left the foreground while the page was up.
    mutating func noteLeft(changeCount: Int) {
        changeCountWhenLeft = changeCount
    }

    /// The app came back: the Agent ID on `pasteboard`, if it should be read and holds one. Each return is
    /// considered once.
    @MainActor
    mutating func takeAgentID(fieldIsEmpty: Bool, from pasteboard: any VoiceSetupPasteboard) -> (Outcome, String?) {
        guard let left = changeCountWhenLeft else { return (.notRead, nil) }
        changeCountWhenLeft = nil
        guard fieldIsEmpty, pasteboard.changeCount != left, pasteboard.hasStrings else { return (.notRead, nil) }
        guard let id = pasteboard.string.flatMap(Self.agentID(in:)) else { return (.notAnID, nil) }
        return (.found, id)
    }

    /// `text`, trimmed, when it is an Agent ID: `agent_` and then letters, digits, `_` or `-`.
    static func agentID(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= maximumLength, trimmed.hasPrefix("agent_") else { return nil }
        let rest = trimmed.dropFirst("agent_".count)
        guard !rest.isEmpty, rest.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
        else { return nil }
        return trimmed
    }
}
