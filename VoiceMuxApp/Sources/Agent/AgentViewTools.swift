import Foundation

/// The agent's own view: `set_agent_view` moves it between the dock pill and the half drawer, and
/// `end_conversation` ends it. `AgentSession` answers both, since they act on the conversation, not the terminal;
/// the catalog's handlers answer only where no session does (tests).
enum AgentViewTools {
    static let setViewName = "set_agent_view"
    static let endName = "end_conversation"
    static let names: Set<String> = [setViewName, endName]

    /// What `set_agent_view` takes.
    enum View: String, CaseIterable {
        case pill, half

        var presentation: AgentPresentation {
            switch self {
            case .pill: .docked
            case .half: .expanded
            }
        }
    }

    static let definitions: [VoiceMuxToolDefinition] = [
        VoiceMuxToolDefinition(
            name: setViewName,
            description: "Shows you as the small pill so the user sees their whole terminal (pill), or as the half "
                + "drawer so they can read the conversation (half); the conversation goes on either way. Returns ok "
                + "and the view. Use pill when the user wants to see the screen, half when they want to read what "
                + "you said.",
            tier: .navigate,
            parameters: .object(
                properties: [
                    "view": .string(description: "pill or half.", enumValues: View.allCases.map(\.rawValue))
                ],
                required: ["view"]
            ),
            needsTerminal: false,
            handler: { _, _ in unanswered }
        ),
        VoiceMuxToolDefinition(
            name: endName,
            description: "Ends this conversation, as the user's X does, once you finish speaking. Returns ok. Use when "
                + "the user says goodbye or asks you to stop. Say a short goodbye first.",
            tier: .navigate,
            parameters: .object(properties: [:], required: []),
            needsTerminal: false,
            handler: { _, _ in unanswered }
        )
    ]

    static let unanswered = AgentToolOutput(["ok": .bool(false), "message": .string("No conversation to change.")])

    /// The view `arguments` name, or why they don't name one.
    static func view(from arguments: Data) throws -> View {
        let args = try AgentToolArguments(arguments)
        let raw = try args.string("view")
        guard let view = View(rawValue: raw.lowercased()) else {
            throw AgentToolArgumentError.invalid("view", message: "view must be pill or half.")
        }
        return view
    }

    // MARK: Ending after the goodbye

    /// How long the agent gets to start its goodbye after the reply, and the most it gets in all.
    static let goodbyeStart: Duration = .milliseconds(800)
    static let goodbyeLimit: Duration = .seconds(3)

    /// Whether to end now, `elapsed` after the reply, with the agent's `activity` and whether it has spoken since.
    /// It ends once a goodbye it began is over, when none began in `goodbyeStart`, and always at `goodbyeLimit`.
    static func shouldEnd(elapsed: Duration, activity: AgentActivity, hasSpoken: Bool) -> Bool {
        if elapsed >= goodbyeLimit { return true }
        if activity == .speaking { return false }
        return hasSpoken || elapsed >= goodbyeStart
    }
}
