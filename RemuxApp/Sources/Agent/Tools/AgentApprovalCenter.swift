import Combine
import Foundation

/// What an approval prompt highlights while it waits.
enum AgentApprovalTarget: Equatable, Sendable {
    case window(String)
    case pane(String)
}

/// A tool call waiting for the user. `id` is the tool call id.
struct AgentApprovalRequest: Identifiable, Equatable, Sendable {
    let id: String
    let toolName: String
    let title: String
    /// The exact text, keys or command the tool would send.
    let detail: String
    let target: AgentApprovalTarget?
    let isMCP: Bool
    /// The original call, run with `RemuxToolRouter.execute(_:)` once approved.
    let call: AgentToolCall
}

/// The queue of tool calls waiting for approval, oldest first.
@MainActor final class AgentApprovalCenter: ObservableObject {
    @Published private(set) var pending: [AgentApprovalRequest] = []

    /// Adds `request`, replacing any earlier request with the same id.
    func enqueue(_ request: AgentApprovalRequest) {
        pending.removeAll { $0.id == request.id }
        pending.append(request)
    }

    /// Removes and returns the request with `id`, or nil when none is waiting.
    /// `approved` is recorded by the caller's reply; the center only dequeues.
    @discardableResult
    func resolve(id: String, approved: Bool) -> AgentApprovalRequest? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        return pending.remove(at: index)
    }
}
