import Foundation

/// What Settings and the voice setup reach ElevenLabs with: where the API key is kept, and how requests are sent.
struct ElevenLabsAccess: Sendable {
    var keyStore: any ElevenLabsKeyStore
    var http: any ElevenLabsToolSync.HTTP

    var agentClient: ElevenLabsAgentClient { ElevenLabsAgentClient(http: http) }

    /// The keychain and `api.elevenlabs.io`, or, under UI tests, stand-ins (`ElevenLabsUITestFakes`): one per
    /// launch, so a key saved in Settings is there in the voice setup.
    #if DEBUG
    @MainActor static var shared: ElevenLabsAccess {
        if let launched { return launched }
        let value = forLaunch()
        launched = value
        return value
    }

    @MainActor private static var launched: ElevenLabsAccess?

    /// Made again on the next read, from the environment then, for an in-process test's new launch (`TestReset`).
    @MainActor static func reloadForInProcessTests() { launched = nil }
    #else
    @MainActor static let shared: ElevenLabsAccess = forLaunch()
    #endif

    @MainActor private static func forLaunch() -> ElevenLabsAccess {
        #if DEBUG || VOICEMUX_LIVE_UI_TESTING
        if let fake = ElevenLabsUITestFakes.access(environment: ProcessInfo.processInfo.environment) { return fake }
        #endif
        return ElevenLabsAccess(keyStore: KeychainAgentCredentialStore(), http: URLSessionHTTP())
    }
}
