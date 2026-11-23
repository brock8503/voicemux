import Foundation

/// The app surface agent tools drive. Task 2 fills this in.
@MainActor protocol RemuxAppControlling: AnyObject {}

enum AgentControlError: LocalizedError, Equatable {
    case noTerminal
    case notFound(kind: String, name: String, hint: String)
    case tmuxOnly
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noTerminal: return "No terminal is open. Call open_session first."
        case .tmuxOnly: return "This works only in tmux sessions."
        case .notFound(let kind, let name, let hint): return "No \(kind) named \(name). \(hint)"
        case .failed(let message): return message
        }
    }
}
