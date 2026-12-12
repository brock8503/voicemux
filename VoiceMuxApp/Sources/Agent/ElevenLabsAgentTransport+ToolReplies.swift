import ElevenLabs

extension ElevenLabsAgentTransport {
    /// Maps an `AgentToolReply` to the SDK reply a `ClientToolHandler` returns or throws.
    static func clientReply(for reply: AgentToolReply) throws -> ClientToolReply {
        switch reply {
        case .result(let text): return .result(text)
        case .pending: return .pending
        case .failure(let message, userRejected: true): throw ClientToolError(message, errorType: .userRejected)
        case .failure(let message, userRejected: false): throw ClientToolError(message)
        }
    }

    /// The SDK event that answers a pending call, or nil when the reply is still `.pending`.
    static func toolResultEvent(callID: String, reply: AgentToolReply) -> ClientToolResultEvent? {
        switch reply {
        case .result(let text):
            return ClientToolResultEvent(toolCallId: callID, result: text)
        case .pending:
            return nil
        case .failure(let message, let userRejected):
            return ClientToolResultEvent(
                toolCallId: callID,
                result: message,
                isError: true,
                errorType: userRejected ? .userRejected : nil)
        }
    }
}
