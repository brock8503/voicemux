import Foundation

extension VoiceMuxToolCatalog {
    /// The tools that change what the user sees of the terminal, answered by the app control without approval.
    static var viewTools: [VoiceMuxToolDefinition] {
        [AgentScroll.definition] + AgentLinks.definitions
    }
}
