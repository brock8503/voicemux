import Foundation
import Observation

/// The Agent Prompt page's state: the agent as loaded, the user's edit of its prompt and first message, and how the
/// last save went. The log gets events, steps and HTTP statuses only: never the key, the prompt, the first message,
/// the agent's ID or its name.
@MainActor @Observable
final class ElevenLabsPromptEditorModel {
    enum Phase: Equatable {
        case loading
        case loadFailed(String)
        case ready
    }

    enum SaveState: Equatable {
        case idle
        case saving
        case saved
        case failed(String)
        /// The agent changed in ElevenLabs since it was loaded: the agent as it is now.
        case conflict(ElevenLabsAgentSettings)
    }

    let agentID: String
    /// Where a saved check-in opening keeps the agent's greeting (`ElevenLabsCheckInOpening`).
    var greetingDefaults = UserDefaults.standard
    private let access: ElevenLabsAccess
    private let copy: @MainActor (String) -> Void

    private(set) var phase = Phase.loading
    private(set) var saveState = SaveState.idle
    private(set) var loaded: ElevenLabsAgentSettings?
    var prompt = "" { didSet { editChanged(oldValue != prompt) } }
    var firstMessage = "" { didSet { editChanged(oldValue != firstMessage) } }

    init(agentID: String, access: ElevenLabsAccess, copy: @escaping @MainActor (String) -> Void) {
        self.agentID = agentID
        self.access = access
        self.copy = copy
    }

    var isEdited: Bool {
        guard let loaded else { return false }
        return prompt != loaded.prompt || firstMessage != loaded.firstMessage
    }

    var isSaving: Bool { saveState == .saving }

    func load() async {
        phase = .loading
        do {
            let settings = try await access.agentClient.load(agentID: agentID, apiKey: try await key())
            adopt(settings)
            ElevenLabsCheckInOpening.noteFirstMessage(settings, agentID: agentID, greetingDefaults)
            phase = .ready
            VoiceMuxLog.info(.agent, "agent.config.loaded")
        } catch {
            phase = .loadFailed(Self.message(error, verb: "read"))
            Self.logFailure(error)
        }
    }

    func save(overwrite: Bool = false) async {
        guard let loaded, !isSaving else { return }
        let (prompt, firstMessage) = (self.prompt, self.firstMessage)
        let fields = ElevenLabsAgentClient.changedFields(prompt: prompt, firstMessage: firstMessage, from: loaded)
        saveState = .saving
        do {
            let outcome = try await access.agentClient.save(
                prompt: prompt, firstMessage: firstMessage, over: loaded,
                agentID: agentID, apiKey: try await key(), overwrite: overwrite
            )
            switch outcome {
            case .conflict(let current):
                saveState = .conflict(current)
                VoiceMuxLog.info(.agent, "agent.config.conflict")
            case .saved(let saved, let restoredTools):
                ElevenLabsCheckInOpening.keepGreeting(
                    from: loaded, savedAs: saved, agentID: agentID, greetingDefaults
                )
                ElevenLabsCheckInOpening.noteFirstMessage(saved, agentID: agentID, greetingDefaults)
                self.loaded = saved
                saveState = .saved
                VoiceMuxLog.info(.agent, "agent.config.saved", ["fields": fields.keys.sorted().joined(separator: ",")])
                if restoredTools {
                    VoiceMuxLog.warning(.agent, "agent.config.toolsRestored", ["count": saved.toolIDs.count])
                }
            }
        } catch {
            saveState = .failed(Self.message(error, verb: "write"))
            Self.logFailure(error)
        }
    }

    /// Leaving the page saves the edit first: true when there is nothing to save or the save went through, false when
    /// the page should stay for a conflict, an error or a save still under way.
    func saveForLeaving() async -> Bool {
        if case .conflict = saveState { return false }
        guard !isSaving else { return false }
        guard isEdited else { return true }
        await save()
        return saveState == .saved
    }

    /// Leaving without the edit: the prompt goes to the clipboard first, as Load the ElevenLabs Version does.
    func discardForLeaving() {
        copy(prompt)
        revert()
        VoiceMuxLog.info(.agent, "agent.config.discarded")
    }

    /// Back to the agent as loaded.
    func revert() {
        guard let loaded else { return }
        adopt(loaded)
    }

    /// After a conflict: the agent as it is now, with the user's prompt copied to the clipboard first.
    func loadTheirs() {
        guard case .conflict(let current) = saveState else { return }
        copy(prompt)
        adopt(current)
        VoiceMuxLog.info(.agent, "agent.config.tookTheirs")
    }

    private func adopt(_ settings: ElevenLabsAgentSettings) {
        loaded = settings
        prompt = settings.prompt
        firstMessage = settings.firstMessage
        saveState = .idle
    }

    /// An edit makes "Saved" or an error about an earlier edit no longer true.
    private func editChanged(_ changed: Bool) {
        guard changed else { return }
        switch saveState {
        case .saved, .failed: saveState = .idle
        case .idle, .saving, .conflict: break
        }
    }

    private func key() async throws -> String {
        guard let key = try await access.keyStore.apiKey() else { throw ElevenLabsKeyStoreError.emptyKey }
        return key
    }

    /// What the page says of a failure. A refused key may only lack the permission: the page says which.
    static func message(_ error: any Error, verb: String) -> String {
        guard let failure = error as? ElevenLabsToolSync.Failure else {
            return error is ElevenLabsKeyStoreError ? "Save an API key first." : error.localizedDescription
        }
        let text = failure.errorDescription ?? "ElevenLabs failed."
        if case .http(_, let status) = failure, status == 401 || status == 403 {
            return text + " The key may not be allowed to \(verb) agents."
        }
        return text
    }

    private static func logFailure(_ error: any Error) {
        let failure = error as? ElevenLabsToolSync.Failure
        VoiceMuxLog.error(.agent, "agent.config.failed", [
            "step": failure?.step?.rawValue ?? "key",
            "status": failure?.errorCode ?? 0
        ], error: error)
    }
}
