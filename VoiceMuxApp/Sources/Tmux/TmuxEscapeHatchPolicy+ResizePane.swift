import Foundation

extension TmuxEscapeHatchPolicy {
    /// `resize-pane` in one form only: one of `-L`, `-R`, `-U` or `-D`, at most one `-t` naming a pane, and an
    /// optional count of cells, as a tmux key binding moves a border. That moves a border inside the window VoiceMux
    /// sizes, so the window keeps its size. Any other resize (`-x`, `-y`, `-M`, `-T`, `-Z`, a second direction, a
    /// target or count a format could change) would fight VoiceMux, which sizes panes and windows to the phone.
    static func sizeDecision(_ name: String, arguments: [String]) -> TmuxEscapeHatchDecision {
        if name == "resize-pane", isDirectionalResize(arguments) { return .allowed }
        return .denied(
            reason: "\(name) would fight VoiceMux, which sizes panes and windows to the phone's screen, "
                + "so the tmux tool can't run it. Only resize-pane -L, -R, -U or -D with an optional count can run."
        )
    }

    private static let directions: Set<String> = ["-L", "-R", "-U", "-D"]
    /// What a pane target may hold: ids (`%3`, `@1`, `$0`), names and tmux's own tokens, but no format.
    private static let targetCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "%@$:.+-_{}!^"))

    private static func isDirectionalResize(_ arguments: [String]) -> Bool {
        var direction: String?
        var target: String?
        var count: String?
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            if directions.contains(word), direction == nil, count == nil {
                direction = word
            } else if word == "-t", target == nil, count == nil, index + 1 < arguments.count {
                index += 1
                target = arguments[index]
            } else if count == nil, !word.isEmpty, word.count <= 4, word.allSatisfy(\.isASCIIDigit) {
                count = word
            } else {
                return false
            }
            index += 1
        }
        guard direction != nil else { return false }
        return target.map { !$0.isEmpty && $0.unicodeScalars.allSatisfy(targetCharacters.contains) } ?? true
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
