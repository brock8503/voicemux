#if DEBUG
import ElevenLabs
@_spi(Experimental) import ElevenLabsWidget

/// Routes the SDK widget's client tool calls through Remux's tool router so the
/// reference widget drives the same tools as the Remux conversation.
///
/// The widget has no approval UI, so a call that needs approval is denied at once
/// and no approval card is left queued.
@MainActor
struct AgentWidgetToolBridge {
    static let approvalsUnavailable = "Approvals are not available in the reference widget."

    let router: RemuxToolRouter

    init(router: RemuxToolRouter) {
        self.router = router
    }

    func handle(_ event: ClientToolCallEvent) async -> ClientToolResultEvent {
        let call = AgentToolCall(
            id: event.toolCallId,
            name: event.toolName,
            arguments: event.parametersData,
            expectsResponse: event.expectsResponse)
        var reply = await router.handle(call)
        if reply == .pending {
            _ = await router.resolveApproval(id: call.id, approved: false)
            reply = .failure(message: Self.approvalsUnavailable, userRejected: true)
        }
        return ElevenLabsAgentTransport.toolResultEvent(callID: call.id, reply: reply)
            ?? ClientToolResultEvent(toolCallId: call.id, result: Self.approvalsUnavailable, isError: true, errorType: .userRejected)
    }
}
#endif
