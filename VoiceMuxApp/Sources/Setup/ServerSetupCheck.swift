import Foundation

/// What the server step's live check found: the sign-in worked as `user`, and whether tmux is there.
struct ServerSetupCheck: Equatable {
    enum Tmux: Equatable {
        case found(version: String?)
        case missing
        /// The listing failed for another reason, so it can't say.
        case unknown
    }

    let user: String
    let tmux: Tmux

    var connectedLine: String { "Connected as \(user)" }

    var tmuxLine: String {
        switch tmux {
        case .found(let version?): "tmux \(version) found"
        case .found(nil): "tmux found"
        case .missing: "tmux not found"
        case .unknown: "Couldn't check for tmux"
        }
    }

    /// From discovery once it has loaded or failed, and the version `tmux -V` gave.
    static func from(discovery: SessionDiscoveryState, user: String, version: String?) -> ServerSetupCheck {
        let tmux: Tmux
        switch discovery.phase {
        case .loaded:
            tmux = .found(version: version)
        default:
            switch discovery.problem {
            case .notFound, .notAtPath: tmux = .missing
            default: tmux = .unknown
            }
        }
        return ServerSetupCheck(user: user, tmux: tmux)
    }
}

/// `tmux -V` output: "tmux 3.5a" is version "3.5a".
enum TmuxVersion {
    /// `executable -V`, the path single-quoted for the server's shell. A leading `~/` becomes `"$HOME"/`, since a
    /// quoted tilde doesn't expand.
    static func command(executable: String) -> String {
        if executable.hasPrefix("~/") {
            return "\"$HOME\"/" + quoted(String(executable.dropFirst(2))) + " -V"
        }
        return quoted(executable) + " -V"
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func parse(_ output: String) -> String? {
        let words = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard words.count == 2, words[0] == "tmux" else { return nil }
        return String(words[1])
    }
}
