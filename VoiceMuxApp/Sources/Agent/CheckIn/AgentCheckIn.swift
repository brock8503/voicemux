import Foundation

/// The check-in client tools, `schedule_check_in` and `cancel_check_in`, and the words around a check-in.
/// `AgentCheckInScheduler` answers both through the session (`AgentSession.checkInTools`); the catalog's handlers
/// answer only where no scheduler is (tests).
enum AgentCheckIn {
    static let scheduleName = "schedule_check_in"
    static let cancelName = "cancel_check_in"

    static let definitions: [VoiceMuxToolDefinition] = [
        VoiceMuxToolDefinition(
            name: scheduleName,
            description: """
                Come back on after a while, for example when a build, a deploy or another agent should be done. Say \
                you'll check back, then stop talking: the conversation goes to standby a moment after your last \
                word, and reopens at the time, opening with the reason. Returns ok and when it's due, or ok false \
                with a message when check-ins are off. A second call replaces the first.
                """,
            tier: .read,
            parameters: .object(
                properties: [
                    "after_seconds": .integer(
                        description: "How long to wait, in seconds, from 30 to 3600.",
                        minimum: AgentCheckInPlan.requestableWaits.lowerBound,
                        maximum: AgentCheckInPlan.requestableWaits.upperBound
                    ),
                    "reason": .string(
                        description: "What you'll check, in a few words after \"back about\", such as \"the build\"."
                    )
                ],
                required: ["after_seconds", "reason"]
            ),
            needsTerminal: false,
            handler: { _, _ in unavailableOutput }
        ),
        VoiceMuxToolDefinition(
            name: cancelName,
            description: "Cancels the check-in schedule_check_in asked for. Returns ok and whether there was one.",
            tier: .read,
            parameters: .object(properties: [:], required: []),
            needsTerminal: false,
            handler: { _, _ in unavailableOutput }
        )
    ]

    /// The longest reason kept, in characters.
    static let reasonLimit = 120

    static func request(from arguments: Data) throws -> AgentCheckInPlan.Request {
        let args = try AgentToolArguments(arguments)
        let after = try args.int("after_seconds", default: nil, in: AgentCheckInPlan.requestableWaits)
        let reason = try args.string("reason").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            throw AgentToolArgumentError.invalid("reason", message: "reason must say what you'll check.")
        }
        return AgentCheckInPlan.Request(after: TimeInterval(after), reason: String(reason.prefix(reasonLimit)))
    }

    static func reply(_ fields: [String: JSONValue]) -> AgentToolReply {
        do {
            return .result(try AgentToolOutput(fields).jsonString())
        } catch {
            VoiceMuxLog.error(.agent, "checkIn.replyFailed", ["error": String(describing: type(of: error))])
            return .failure(message: "The check-in couldn't be answered.", userRejected: false)
        }
    }

    static let unavailableOutput = AgentToolOutput([
        "ok": .bool(false), "message": .string("Check-ins aren't available here.")
    ])
    static let unavailable = AgentToolReply.failure(message: "Check-ins aren't available here.", userRejected: false)
    static let offMessage = "Check-ins are off, or this isn't a voice conversation; don't promise to come back."

    // MARK: Words

    /// How a check-in carries the quiet conversation on.
    static let carryOn = AgentCarryOn(
        divider: "Checked in",
        introduction: "The conversation went quiet and you checked back in; the user may not be looking."
    )
    /// What a check-in opens with (`remux_opening`): the agent's reason when it asked for this one, else news.
    static func opening(reason: String?) -> String {
        reason.map { "Checking back about \($0)." } ?? "Checking in: something changed on screen."
    }
    static let givingUpOpening = "It's been quiet for a while, so I'll stop checking in. Tap me when you need me."
    /// The dock's line once the last check-in's call ends.
    static let stoppedLine = "Stopped checking in after 2 hours of quiet"
    /// The end reason when ElevenLabs hangs up: `ElevenLabsAgentTransport` sends this for `.agentEnded`.
    static let agentHungUp = "The agent ended the conversation."
}
