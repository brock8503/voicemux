import Foundation

/// Where the ElevenLabs API key is kept once the user asks VoiceMux to keep it: Settings' Save Key, or the voice
/// setup's Remember this key. Settings edits the agent with it, and the setup gives the agent its tools with it.
/// Conversations never use it: they take a short-lived token from the user's token endpoint.
protocol ElevenLabsKeyStore: Sendable {
    func apiKey() async throws -> String?
    /// Keeps `key`, trimmed. An empty key is refused rather than kept.
    func saveAPIKey(_ key: String) async throws
    func removeAPIKey() async throws
}

enum ElevenLabsKeyStoreError: LocalizedError, Equatable, Sendable {
    case emptyKey

    var errorDescription: String? { "Enter an API key." }
}

enum ElevenLabsKey {
    /// The key as typed or pasted, without the spaces and line breaks a paste brings along; nil when nothing is left.
    static func trimmed(_ key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The key goes in the agent credentials' keychain service under its own account, as a generic password readable
/// only on this device once it is unlocked (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) and never synchronized,
/// so it doesn't reach iCloud Keychain or come back from a backup. It is never logged.
extension KeychainAgentCredentialStore: ElevenLabsKeyStore {
    static let apiKeyAccount = "elevenlabs-api-key"

    func apiKey() async throws -> String? {
        guard let data = try read(account: Self.apiKeyAccount) else { return nil }
        guard let key = String(data: data, encoding: .utf8) else {
            throw KeychainAgentCredentialStoreError.invalidPayload
        }
        return key
    }

    func saveAPIKey(_ key: String) async throws {
        guard let key = ElevenLabsKey.trimmed(key) else { throw ElevenLabsKeyStoreError.emptyKey }
        try write(Data(key.utf8), account: Self.apiKeyAccount)
        VoiceMuxLog.info(.agent, "elevenlabs.key.saved")
    }

    func removeAPIKey() async throws {
        try delete(account: Self.apiKeyAccount)
        VoiceMuxLog.info(.agent, "elevenlabs.key.removed")
    }
}

actor InMemoryElevenLabsKeyStore: ElevenLabsKeyStore {
    private var key: String?

    init(apiKey: String? = nil) {
        key = apiKey.flatMap(ElevenLabsKey.trimmed)
    }

    func apiKey() async throws -> String? { key }

    func saveAPIKey(_ key: String) async throws {
        guard let key = ElevenLabsKey.trimmed(key) else { throw ElevenLabsKeyStoreError.emptyKey }
        self.key = key
        VoiceMuxLog.info(.agent, "elevenlabs.key.saved")
    }

    func removeAPIKey() async throws {
        key = nil
        VoiceMuxLog.info(.agent, "elevenlabs.key.removed")
    }
}
