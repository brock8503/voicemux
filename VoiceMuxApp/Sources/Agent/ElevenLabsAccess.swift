import Foundation

/// What Settings and the voice setup reach ElevenLabs with: where the API key is kept, and how requests are sent.
struct ElevenLabsAccess: Sendable {
    var keyStore: any ElevenLabsKeyStore
    var http: any ElevenLabsToolSync.HTTP

    var agentClient: ElevenLabsAgentClient { ElevenLabsAgentClient(http: http) }

    /// The keychain and `api.elevenlabs.io`, or, under UI tests, stand-ins (`ElevenLabsUITestFakes`): one per
    /// launch, so a key saved in Settings is there in the voice setup.
    @MainActor static let shared: ElevenLabsAccess = {
        #if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if let fake = ElevenLabsUITestFakes.access(environment: ProcessInfo.processInfo.environment) { return fake }
        #endif
        return ElevenLabsAccess(keyStore: KeychainAgentCredentialStore(), http: URLSessionHTTP())
    }()
}
