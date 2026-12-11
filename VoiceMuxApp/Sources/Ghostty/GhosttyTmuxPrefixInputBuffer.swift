import Foundation

/// Holds tmux's prefix key so the key after it can act as tmux's prefix table says, since control-mode input never
/// reaches tmux's key tables. A lone prefix still reaches the pane once its flush token fires.
///
/// Until the server's table has been read (`keyTable` nil) only Ctrl+B is held, and only Ctrl+B [ means anything:
/// it opens copy mode; any other key goes to the pane after the prefix. With the table, the server's `prefix` and
/// `prefix2` are held, the key after one runs its binding, and an unbound key is dropped, as tmux drops it. Text
/// that is more than one key goes to the pane after the prefix as typed. A repeatable binding's key runs it again,
/// without the prefix, until `repeat-time` passes without it; any other key ends that and is handled as usual.
struct GhosttyTmuxPrefixInputBuffer: Equatable {
    enum Action: Equatable {
        case submit(String)
        case armPrefix(token: UInt64)
        case enterCopyMode(fallbackInput: String)
        case runBinding(TmuxKeyBinding)
        /// An unbound key after the prefix: nothing reaches the pane.
        case dropKey
    }

    static let defaultPrefixInput = "\u{2}"

    private var pendingInput: String?
    private var flushToken: UInt64 = 0
    /// Until when a repeatable binding's key runs it again.
    private var repeatDeadline: TimeInterval?

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    mutating func handleText(
        _ text: String,
        keyTable: TmuxPrefixKeyTable? = nil,
        now: TimeInterval = GhosttyTmuxPrefixInputBuffer.now
    ) -> Action {
        guard let keyTable else { return handleTextWithoutTable(text) }
        let key = TmuxKey(inputText: text)
        if let action = key.flatMap({ repeated($0, keyTable: keyTable, now: now) }) { return action }
        if let pendingInput {
            self.pendingInput = nil
            invalidateFlushToken()
            guard let key else { return .submit(pendingInput + text) }
            return bound(key, keyTable: keyTable, now: now)
        }
        guard let key, keyTable.isPrefix(key) else { return .submit(text) }
        pendingInput = text
        invalidateFlushToken()
        return .armPrefix(token: flushToken)
    }

    /// A key that came as a key event, such as an arrow: its binding after the prefix or within a repeat, else
    /// nil, and the caller sends any pending prefix and the key on.
    mutating func handleKey(
        _ key: TmuxKey,
        keyTable: TmuxPrefixKeyTable,
        now: TimeInterval = GhosttyTmuxPrefixInputBuffer.now
    ) -> Action? {
        if let action = repeated(key, keyTable: keyTable, now: now) { return action }
        guard pendingInput != nil else { return nil }
        pendingInput = nil
        invalidateFlushToken()
        return bound(key, keyTable: keyTable, now: now)
    }

    mutating func flushPendingInput() -> String? {
        guard let pendingInput else { return nil }
        self.pendingInput = nil
        invalidateFlushToken()
        return pendingInput
    }

    mutating func flushPendingInput(matching token: UInt64) -> String? {
        guard flushToken == token else { return nil }
        return flushPendingInput()
    }

    private mutating func handleTextWithoutTable(_ text: String) -> Action {
        if let pendingInput {
            self.pendingInput = nil
            invalidateFlushToken()

            guard text == "[" else {
                return .submit(pendingInput + text)
            }

            return .enterCopyMode(fallbackInput: pendingInput + text)
        }

        guard text == Self.defaultPrefixInput else {
            return .submit(text)
        }

        pendingInput = text
        invalidateFlushToken()
        return .armPrefix(token: flushToken)
    }

    /// The binding `key` runs again while a repeat lasts; nil ends the repeat.
    private mutating func repeated(_ key: TmuxKey, keyTable: TmuxPrefixKeyTable, now: TimeInterval) -> Action? {
        guard let deadline = repeatDeadline else { return nil }
        repeatDeadline = nil
        guard now < deadline, let binding = keyTable.binding(for: key), binding.repeats else { return nil }
        repeatDeadline = now + keyTable.repeatTime
        return .runBinding(binding)
    }

    private mutating func bound(_ key: TmuxKey, keyTable: TmuxPrefixKeyTable, now: TimeInterval) -> Action {
        guard let binding = keyTable.binding(for: key) else { return .dropKey }
        if binding.repeats { repeatDeadline = now + keyTable.repeatTime }
        return .runBinding(binding)
    }

    private mutating func invalidateFlushToken() {
        flushToken &+= 1
    }
}
