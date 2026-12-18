import Foundation

/// Tools the app once offered and has since removed. The sync touches only the catalog's own names, so a removed
/// tool stayed on the agent: after Herdr went (2026-11-28) the agent still had open_herdr_workspace and called it to
/// read a pane, and the app answered that it doesn't know the tool. The sync detaches these, and drops their inline
/// copies, as it does a catalog tool the catalog no longer has; their workspace tools are never deleted.
extension ElevenLabsToolSync {
    static let retiredNames: Set<String> = ["list_agents", "open_herdr_workspace"]

    func isRetiredClient(_ config: [String: JSONValue]) -> Bool {
        guard config["type"] == .string("client"), case .string(let name)? = config["name"] else { return false }
        return Self.retiredNames.contains(name) && !catalogNames.contains(name)
    }
}
