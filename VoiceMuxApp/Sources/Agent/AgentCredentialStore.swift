import Foundation
import Security

protocol AgentCredentialStore: Sendable {
    func loadConfiguration() async throws -> AgentConfiguration?
    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws
    func appSecret() async throws -> String?
}

enum KeychainAgentCredentialStoreError: LocalizedError, Sendable {
    case loadFailed(OSStatus)
    case saveFailed(OSStatus)
    case deleteFailed(OSStatus)
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .loadFailed(let status):
            return "VoiceMux could not load the agent settings from Keychain (\(status))."
        case .saveFailed(let status):
            return "VoiceMux could not save the agent settings in Keychain (\(status))."
        case .deleteFailed(let status):
            return "VoiceMux could not delete the agent settings from Keychain (\(status))."
        case .invalidPayload:
            return "VoiceMux received an invalid Keychain agent settings payload."
        }
    }
}

/// Stores the configuration JSON and the app secret as two separate generic-password items.
actor KeychainAgentCredentialStore: AgentCredentialStore {
    static let defaultService = "io.github.brock8503.voicemux.agent-credentials"
    static let defaultConfigurationAccount = "configuration"
    static let defaultSecretAccount = "app-secret"

    private let service: String
    private let configurationAccount: String
    private let secretAccount: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        service: String = KeychainAgentCredentialStore.defaultService,
        configurationAccount: String = KeychainAgentCredentialStore.defaultConfigurationAccount,
        secretAccount: String = KeychainAgentCredentialStore.defaultSecretAccount
    ) {
        self.service = service
        self.configurationAccount = configurationAccount
        self.secretAccount = secretAccount
    }

    func loadConfiguration() async throws -> AgentConfiguration? {
        guard let data = try read(account: configurationAccount) else { return nil }
        do {
            return try decoder.decode(AgentConfiguration.self, from: data)
        } catch {
            throw KeychainAgentCredentialStoreError.invalidPayload
        }
    }

    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {
        let configurationData = try encoder.encode(configuration)
        // The secret goes first so a failed secret write leaves the previous configuration intact.
        if let appSecret, !appSecret.isEmpty {
            try write(Data(appSecret.utf8), account: secretAccount)
        } else {
            try delete(account: secretAccount)
        }
        try write(configurationData, account: configurationAccount)
    }

    func appSecret() async throws -> String? {
        guard let data = try read(account: secretAccount) else { return nil }
        guard let secret = String(data: data, encoding: .utf8) else {
            throw KeychainAgentCredentialStoreError.invalidPayload
        }
        return secret
    }

    func deleteAll() async throws {
        try delete(account: configurationAccount)
        try delete(account: secretAccount)
        try delete(account: Self.apiKeyAccount)
    }

    func read(account: String) throws -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query(account: account, returnData: true) as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainAgentCredentialStoreError.loadFailed(status) }
        guard let data = item as? Data else { throw KeychainAgentCredentialStoreError.invalidPayload }
        return data
    }

    func write(_ data: Data, account: String) throws {
        let base = query(account: account, returnData: false)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = base
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainAgentCredentialStoreError.saveFailed(addStatus)
            }
            return
        }
        guard updateStatus == errSecSuccess else {
            throw KeychainAgentCredentialStoreError.saveFailed(updateStatus)
        }
    }

    func delete(account: String) throws {
        let status = SecItemDelete(query(account: account, returnData: false) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainAgentCredentialStoreError.deleteFailed(status)
        }
    }

    private func query(account: String, returnData: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        if returnData {
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
        }
        return query
    }
}

actor InMemoryAgentCredentialStore: AgentCredentialStore {
    private var configuration: AgentConfiguration?
    private var secret: String?
    /// Reads of the configuration fail, as a Keychain read does while the phone is locked.
    private var failsLoads: Bool

    init(configuration: AgentConfiguration? = nil, appSecret: String? = nil, failsLoads: Bool = false) {
        self.configuration = configuration
        self.secret = appSecret.flatMap { $0.isEmpty ? nil : $0 }
        self.failsLoads = failsLoads
    }

    func setFailsLoads(_ fails: Bool) { failsLoads = fails }

    func loadConfiguration() async throws -> AgentConfiguration? {
        if failsLoads { throw KeychainAgentCredentialStoreError.loadFailed(errSecInteractionNotAllowed) }
        return configuration
    }

    func save(_ configuration: AgentConfiguration, appSecret: String?) async throws {
        self.configuration = configuration
        self.secret = appSecret.flatMap { $0.isEmpty ? nil : $0 }
    }

    func appSecret() async throws -> String? { secret }
}

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
extension InMemoryAgentCredentialStore {
    /// UI tests' store with no agent; `VOICEMUX_UI_TEST_AGENT_CONFIG=unreadable` makes its reads fail.
    static func uiTesting() -> InMemoryAgentCredentialStore {
        InMemoryAgentCredentialStore(
            failsLoads: VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_AGENT_CONFIG"] == "unreadable"
        )
    }
}
#endif
