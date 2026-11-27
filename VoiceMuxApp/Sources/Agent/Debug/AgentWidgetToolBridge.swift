#if DEBUG
import ElevenLabs
@_spi(Experimental) import ElevenLabsWidget

/// Routes the SDK widget's client tool calls through VoiceMux's tool router so the
/// reference widget drives the same tools as the VoiceMux conversation.
///
/// The widget has no approval UI, so a call that needs approval is denied at once
/// and no approval card is left queued.
///
/// No VoiceMux conversation runs while the widget is on, so the router's own conversation source would refuse
/// every call. The widget's calls are stamped with `conversation` instead, the widget's session
/// (`VoiceMuxRootModel.agentWidgetSession`), and refused once it ends.
@MainActor
struct AgentWidgetToolBridge {
    static let approvalsUnavailable = "Approvals are not available in the reference widget."

    let router: VoiceMuxToolRouter
    let conversation: @MainActor () -> Int

    func handle(_ event: ClientToolCallEvent) async -> ClientToolResultEvent {
        let call = AgentToolCall(
            id: event.toolCallId,
            name: event.toolName,
            arguments: event.parametersData,
            expectsResponse: event.expectsResponse)
        let reply = await router.handle(call, conversation: conversation)
        if reply == .pending {
            _ = await router.resolveApproval(id: call.id, approved: false)
        }
        return Self.resultEvent(callID: call.id, reply: reply)
    }

    /// The SDK event that answers `callID` with `reply`. A pending reply becomes a denial.
    static func resultEvent(callID: String, reply: AgentToolReply) -> ClientToolResultEvent {
        switch reply {
        case .result(let text):
            return ClientToolResultEvent(toolCallId: callID, result: text)
        case .pending:
            return ClientToolResultEvent(
                toolCallId: callID, result: approvalsUnavailable, isError: true, errorType: .userRejected)
        case .failure(let message, let userRejected):
            return ClientToolResultEvent(
                toolCallId: callID, result: message, isError: true, errorType: userRejected ? .userRejected : nil)
        }
    }
}
#endif
