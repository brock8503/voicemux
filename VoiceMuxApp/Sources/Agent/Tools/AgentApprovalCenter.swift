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

/// A tool call waiting for the user. `id` is the tool call id, or for an MCP call `AgentMCP.recordID` of it.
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
    /// An MCP call held by the agent's host server: it has no target or scope, and approving it answers the
    /// agent (`AgentSession.answerMCPApproval`) instead of running anything in the app.
    let isMCP: Bool
    /// The call as the agent sent it. Run a client call by passing this whole request to
    /// `VoiceMuxToolRouter.execute(_:)`, which applies the pinned pane and scope;
    /// never run `call` on its own. An MCP call's `call.id` is the agent's call id.
    let call: AgentToolCall
    /// When the call reached the router. The agent stops waiting a fixed time after that, so an
    /// approved call gets only what is left of that time.
    var enqueuedAt: ContinuousClock.Instant = .now
    /// The conversation the call came from (`AgentSession.conversation` when it reached the router). It
    /// runs only while that conversation is current.
    var conversation: Int = 0
    /// For an MCP call, the host server's name as Settings has it (`AgentConfiguration.hostServerName`); nil
    /// otherwise, or when none is set. Not escaped.
    var hostServer: String? = nil
    /// For an MCP call, the tmux target the host server acts on as the call names it: the pane `target` of
    /// host_run and host_send_keys, the `session` of host_new_window. Nil otherwise. Not escaped.
    var hostTarget: String? = nil
}

extension AgentApprovalRequest {
    /// The request for an MCP call the host server holds: titled in plain words, its detail the exact command,
    /// keys (as `AgentHostKeys.detail` shows them) or window name ("New window" when it has none), with secrets
    /// scrubbed by `redactor` and escaped, as the router escapes a client call's. It names the host server
    /// `serverName` and the tmux target the call acts on. No `target`, so nothing is outlined in the app's
    /// terminal, and no scope.
    @MainActor static func hostServer(
        _ approval: AgentMCPApproval,
        conversation: Int,
        serverName: String?,
        redactor: any AgentOutputRedacting = AgentSecretRedactor()
    ) -> AgentApprovalRequest {
        let call = approval.call
        let args = try? AgentToolArguments(call.arguments)
        // A call whose arguments don't parse, or a tool without copy of its own, shows its arguments as sent.
        let detail: String? = switch call.name {
        case "host_run": try? args?.string("command")
        case "host_new_window": args == nil ? nil : (try? args?.stringIfPresent("name")) ?? newWindowDetail
        default: nil
        }
        let keys = call.name == "host_send_keys" ? try? args?.strings("keys") : nil
        let hostTarget: String? = switch call.name {
        case "host_run", "host_send_keys": try? args?.stringIfPresent("target")
        case "host_new_window": try? args?.stringIfPresent("session")
        default: nil
        }
        let shown = keys.map { AgentHostKeys.detail($0, redactor: redactor) }
            ?? VoiceMuxToolRouter.escapingNonPrintables(redactor.scrub(detail ?? String(decoding: call.arguments, as: UTF8.self)))
        return AgentApprovalRequest(
            id: AgentMCP.recordID(call.id),
            toolName: VoiceMuxToolRouter.escapingNonPrintables(call.name),
            title: AgentApprovalCopy.hostTitle(call.name),
            detail: shown,
            target: nil,
            scope: nil,
            isMCP: true,
            call: call,
            conversation: conversation,
            hostServer: serverName,
            hostTarget: hostTarget
        )
    }

    /// The detail of a host_new_window call that names no window.
    static let newWindowDetail = "New window"
}

/// How an approval card shows the keys of a host_send_keys call. The host server sends an item that is a key
/// name as that key and types every other item literally, with nothing between items, so the card must keep
/// the two apart: `["echo", "Enter", "rm -rf ~", "Enter"]` runs two commands, and reads as
/// `"echo" [Enter] "rm -rf ~" [Enter]`.
enum AgentHostKeys {
    /// A copy of the host server's `isKeyName` (`tools/voicemux-mcp/src/tmux.ts`). Both pass
    /// `tools/voicemux-mcp/test/key-name-vectors.json`, so change them together.
    static func isKeyName(_ item: String) -> Bool {
        if namedKeys.contains(item) { return true }
        let scalars = Array(item.unicodeScalars)
        let isLower = { (s: Unicode.Scalar) in ("a"..."z").contains(s) }
        let isLetter = { (s: Unicode.Scalar) in isLower(s) || ("A"..."Z").contains(s) }
        if scalars.count == 3, scalars[1] == "-" {
            if scalars[0] == "C" { return isLower(scalars[2]) }
            if scalars[0] == "M" { return isLetter(scalars[2]) }
        }
        return functionKeys.contains(item)
    }

    private static let namedKeys: Set<String> = [
        "Enter", "Escape", "Tab", "BSpace", "Space",
        "Up", "Down", "Left", "Right", "Home", "End",
        "PageUp", "PPage", "PageDown", "NPage",
    ]
    private static let functionKeys = Set((1...12).map { "F\($0)" })

    /// The items in order, separated by spaces: a key name in brackets (`[Enter]`, `[C-c]`), any other item in
    /// double quotes with its secrets scrubbed by `redactor`, escaped as `VoiceMuxToolRouter.escapingNonPrintables`
    /// escapes (so `\` shows as `\\`), and `"` shown as `\"`. Bracketed text such as `[Enter]` is therefore
    /// quoted, never confused with the key.
    @MainActor static func detail(_ keys: [String], redactor: any AgentOutputRedacting) -> String {
        keys.map { item in
            if isKeyName(item) { return "[\(item)]" }
            let escaped = VoiceMuxToolRouter.escapingNonPrintables(redactor.scrub(item))
            return "\"" + escaped.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        .joined(separator: " ")
    }
}

/// The queue of tool calls waiting for approval, oldest first.
///
/// The owner must call `cancelAll(reason:)` (or `VoiceMuxToolRouter.cancelAllApprovals(reason:)`)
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
