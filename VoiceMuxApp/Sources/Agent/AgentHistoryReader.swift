import Foundation

/// One item of a backend's chat history as the transport reads it: the ElevenLabs SDK's `Message` or tool call,
/// whose initializers are internal to the SDK, so the reading can be unit-tested.
enum AgentHistoryItem: Equatable, Sendable {
    case user(AgentHistoryMessage)
    case agent(AgentHistoryMessage)
    case tool(id: String, callID: String, name: String)
}

struct AgentHistoryMessage: Equatable, Sendable {
    let id: String
    let text: String
    let isFinal: Bool
    /// The server's turn-scoped event id; nil for a message typed in the app.
    let eventID: Int?
}

/// Reads a backend's chat history into transcript entries, and keeps the user's line still being transcribed in
/// one place as it grows.
///
/// The SDK gives a tentative user transcript a new id on every update, and its final transcript either takes the
/// last update's id or a new one. The reader gives the line one id from its first tentative update and hands that
/// id to the final message that replaces it, so the transcript grows one bubble in place and keeps it when the
/// words settle. A typed user message (no event id) is left out: the session already shows it as a local item.
struct AgentHistoryReader {
    /// The id the line being transcribed goes by, from its first tentative update until its final message.
    private var liveLineID: String?
    /// The id each final user message took, by its history id.
    private var settledIDs: [String: String] = [:]
    private var lineCount = 0

    mutating func entries(from items: [AgentHistoryItem]) -> [AgentHistoryEntry] {
        items.compactMap { item in
            switch item {
            case .user(let message):
                return userEntry(message)
            case .agent(let message):
                return AgentHistoryEntry(id: message.id, kind: .agent(message.text, isFinal: message.isFinal))
            case .tool(let id, let callID, let name):
                return AgentHistoryEntry(id: id, kind: .tool(callID: callID, name: name))
            }
        }
    }

    private mutating func userEntry(_ message: AgentHistoryMessage) -> AgentHistoryEntry? {
        guard message.eventID != nil else { return nil }
        return AgentHistoryEntry(id: id(for: message), kind: .user(message.text))
    }

    private mutating func id(for message: AgentHistoryMessage) -> String {
        guard message.isFinal else {
            if let liveLineID { return liveLineID }
            lineCount += 1
            let id = "user-line-\(lineCount)"
            liveLineID = id
            return id
        }
        if let settled = settledIDs[message.id] { return settled }
        let id = liveLineID ?? message.id
        liveLineID = nil
        settledIDs[message.id] = id
        return id
    }
}
