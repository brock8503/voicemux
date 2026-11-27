import Foundation

/// How the agent's tools resolve a name the agent gives (a server's, a session's) to the one it means: the
/// element named exactly so (after trimming spaces), else the only one named so ignoring case. Two named so
/// ignoring case and none exactly is ambiguous: nil. Home's "Opening…" row resolves the same way, so it
/// outlines only the row the tool opens.
enum AgentNameMatch {
    static func match<Element>(_ name: String, in elements: [Element], name key: KeyPath<Element, String>) -> Element? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let exact = elements.first(where: { $0[keyPath: key] == trimmed }) { return exact }
        let folded = elements.filter { $0[keyPath: key].caseInsensitiveCompare(trimmed) == .orderedSame }
        return folded.count == 1 ? folded[0] : nil
    }
}
