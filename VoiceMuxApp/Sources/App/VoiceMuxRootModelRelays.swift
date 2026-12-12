import Foundation

/// Lets the root model's `AgentSession` reach the model, which it is made before.
@MainActor
final class AgentSessionSource {
    weak var model: VoiceMuxRootModel?

    func makeTransport() throws -> any AgentTransport {
        guard let model else { throw AgentConfigurationError.missingAgent }
        return try model.makeAgentTransport()
    }

    func dynamicVariables() -> [String: String] {
        model?.agentDynamicVariablesForStart() ?? AgentContextBuilder.dynamicVariables(from: .home)
    }
}

/// Lets the network path observer, made before the root model exists, reach it once it does.
@MainActor final class VoiceMuxNetworkPathRelay {
    weak var model: VoiceMuxRootModel?
}
