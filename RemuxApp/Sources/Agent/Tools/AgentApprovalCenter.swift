import Combine
import Foundation

/// What an approval prompt highlights while it waits.
enum AgentApprovalTarget: Equatable, Sendable {
    /// The window's stable id (`@3` for tmux, the tab id for Herdr), resolved when the call was queued.
    case window(String)
    case pane(String)
}

/// The server and session an approval was granted in.
struct AgentApprovalScope: Hashable, Sendable {
    let server: String
    let session: String
}

/// A tool call waiting for the user. `id` is the tool call id.
struct AgentApprovalRequest: Identifiable, Equatable, Sendable {
    let id: String
    let toolName: String
    let title: String
    /// The exact text, keys or command the tool would send.
    let detail: String
    let target: AgentApprovalTarget?
    /// For pane, window and session tools, the session on screen when the
    /// call was queued (nil on Home). Execution is refused anywhere else.
    let scope: AgentApprovalScope?
    let isMCP: Bool
    /// The call as the agent sent it. Run it by passing this whole request to
    /// `RemuxToolRouter.execute(_:)`, which applies the pinned pane and scope;
    /// never run `call` on its own.
    let call: AgentToolCall
    /// When the call reached the router. The agent stops waiting a fixed time after that, so an
    /// approved call gets only what is left of that time.
    var enqueuedAt: ContinuousClock.Instant = .now
    /// The conversation the call came from (`AgentSession.conversation` when it reached the router). It
    /// runs only while that conversation is current.
    var conversation: Int = 0
}

/// The queue of tool calls waiting for approval, oldest first.
///
/// The owner must call `cancelAll(reason:)` (or `RemuxToolRouter.cancelAllApprovals(reason:)`)
/// whenever the conversation that issued these calls ends, fails or is torn
/// down, and fail each returned call as user-rejected, so no approval can run
/// a call for a conversation that is gone. `AgentApprovalCoordinator` does this for the app.
@MainActor final class AgentApprovalCenter: ObservableObject {
    @Published private(set) var pending: [AgentApprovalRequest] = []
    /// Why the queue was last cleared by `cancelAll(reason:)`, for the UI.
    @Published private(set) var lastCancellationReason: String?

    /// Adds `request` and returns true, or returns false without changing
    /// anything when a request with the same id is already waiting. A false
    /// return only refuses the newcomer: callers must not treat it as an
    /// answer to the earlier request, which stays pending until resolved.
    @discardableResult
    func enqueue(_ request: AgentApprovalRequest) -> Bool {
        guard !pending.contains(where: { $0.id == request.id }) else { return false }
        pending.append(request)
        return true
    }

    /// Removes and returns the request with `id`, or nil when none is waiting.
    /// `approved` is recorded by the caller's reply; the center only dequeues.
    @discardableResult
    func resolve(id: String, approved: Bool) -> AgentApprovalRequest? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        return pending.remove(at: index)
    }

    /// Removes every waiting request and returns them, oldest first.
    @discardableResult
    func cancelAll(reason: String) -> [AgentApprovalRequest] {
        let cancelled = pending
        pending = []
        lastCancellationReason = reason
        return cancelled
    }
}
