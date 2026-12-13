import SwiftUI

/// Over the draft when the agent never answered the last message (`AgentReplyWatchdog`): says so, and Try Again
/// sends the message again. The drawer's own notice, as the microphone banner is.
struct AgentUnansweredRow: View {
    let tryAgain: () -> Void

    static let title = "The agent hasn't answered"
    static let line = "The reply never came. Try sending your message again."

    var body: some View {
        VoiceMuxNotice(
            severity: .warning,
            systemImage: "clock.badge.exclamationmark",
            title: Self.title,
            line: Self.line,
            actions: [.init(title: "Try Again", identifier: "agent.drawer.tryAgain") { tryAgain() }],
            identifier: "agent.drawer.unanswered"
        )
        .padding(.horizontal, 12)
    }
}
