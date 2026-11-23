import Foundation

enum AgentMode: Equatable, Sendable { case text, voice }
enum AgentPhase: Equatable, Sendable { case idle, connecting, live, ended(reason: String?), failed(message: String) }
enum AgentActivity: Equatable, Sendable { case listening, thinking, speaking }
enum AgentPresentation: Equatable, Sendable { case hidden, docked, expanded, voice }
enum AgentToolTier: String, Codable, Sendable { case read, navigate, act, destructive }

struct AgentToolCall: Equatable, Sendable {
    let id: String
    let name: String
    let arguments: Data
    let expectsResponse: Bool
}

enum AgentToolReply: Equatable, Sendable {
    case result(String)
    case pending
    case failure(message: String, userRejected: Bool)
}

enum AgentToolStatus: Equatable, Sendable { case running, done, failed(String), awaitingApproval, denied }

extension AgentToolReply {
    /// The status a tool record shows once the handler returned this reply.
    var toolStatus: AgentToolStatus {
        switch self {
        case .result: return .done
        case .pending: return .awaitingApproval
        case .failure(_, userRejected: true): return .denied
        case .failure(let message, userRejected: false): return .failed(message)
        }
    }
}

struct AgentToolRecord: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    /// One line, for example `pane: "%3", lines: 40`.
    let summary: String
    var status: AgentToolStatus
}

enum AgentTranscriptItem: Equatable, Identifiable, Sendable {
    case user(id: String, text: String)
    case agent(id: String, text: String, isFinal: Bool)
    case tool(AgentToolRecord)
    /// A line across the transcript, where one conversation carried on as another ("Switched to voice").
    case divider(id: String, text: String)

    var id: String {
        switch self {
        case .user(let id, _), .agent(let id, _, _), .divider(let id, _): return id
        case .tool(let record): return record.id
        }
    }
}

enum AgentTransportEvent: Sendable {
    case phase(AgentPhase), activity(AgentActivity), transcript([AgentTranscriptItem]), audioLevel(Float)
    case mcpApprovalRequested(AgentToolRecord)
}

/// A conversation backend.
///
/// Tool replies: the transport invokes `toolHandler` for each tool call and delivers the
/// RETURNED reply to the backend itself (`.result` as a result, `.failure` as an error).
/// A `.pending` return leaves the call open; the owning `AgentSession` resolves it later
/// through `sendToolResult`, which is used only for that purpose. When the call has
/// `expectsResponse == false` the transport still invokes the handler but delivers nothing.
@MainActor protocol AgentTransport: AnyObject {
    var events: AsyncStream<AgentTransportEvent> { get }
    var toolHandler: (@MainActor (AgentToolCall) async -> AgentToolReply)? { get set }
    func start(mode: AgentMode, dynamicVariables: [String: String]) async throws
    func end() async
    func send(text: String) async throws
    func updateContext(_ text: String) async throws
    func setMicMuted(_ muted: Bool) async throws
    func sendToolResult(callID: String, reply: AgentToolReply) async throws
    func answerMCPApproval(callID: String, approved: Bool) async throws
}

enum AgentConfigurationError: LocalizedError, Equatable {
    case missingAgent
    case tokenRequestFailed(status: Int?)

    var errorDescription: String? {
        switch self {
        case .missingAgent:
            return "Set up the agent in Settings first."
        case .tokenRequestFailed:
            return "Couldn't get a conversation token. Check the token endpoint in Settings."
        }
    }
}
