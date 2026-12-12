import Combine
import XCTest
@testable import VoiceMux

/// The Voice step and a kept API key: a kept key syncs when none is typed, and Remember this key keeps a typed one
/// only once the sync it gave succeeded.
@MainActor
final class VoiceSetupRememberKeyTests: XCTestCase {
    private let id = "agent_01jxremember"
    private var api = KeyRecordingAPI()
    private let callUpdates = PassthroughSubject<VoiceSetupCall.Update, Never>()

    private func makeStep(keyStore: InMemoryElevenLabsKeyStore) -> VoiceSetupStep {
        VoiceSetupStep(dependencies: .init(
            configuration: { nil },
            save: { _, _ in },
            makeSync: { [api] _ in
                ElevenLabsToolSync(http: api, desired: [[
                    "type": .string("client"), "name": .string("list_servers"), "description": .string("d")
                ]], catalogNames: ["list_servers"])
            },
            makeCall: { [callUpdates] in
                VoiceSetupCall(updates: callUpdates.eraseToAnyPublisher(), launch: {}, end: {})
            },
            pasteboard: { NoPasteboard() },
            fullControl: false,
            keyStore: keyStore
        ))
    }

    private func sync(_ step: VoiceSetupStep) async throws {
        step.agentIDText = id
        step.planSync()
        try await waitFor { if case .planned = step.syncState { true } else { false } }
        step.applySync()
        try await waitFor {
            switch step.syncState {
            case .synced, .failed: true
            default: false
            }
        }
    }

    func testAKeptKeySyncsWithNothingTyped() async throws {
        let store = InMemoryElevenLabsKeyStore(apiKey: "sk_kept")
        let step = makeStep(keyStore: store)
        await step.refreshSavedKey()
        XCTAssertTrue(step.hasSavedKey)
        XCTAssertTrue(step.hasKey)
        step.agentIDText = id
        XCTAssertTrue(step.canPlanSync, "a kept key is enough to sync")
        try await sync(step)
        guard case .synced = step.syncState else { return XCTFail("\(step.syncState)") }
        XCTAssertEqual(Set(api.keys), ["sk_kept"])
    }

    func testATypedKeyWinsOverAKeptOne() async throws {
        let store = InMemoryElevenLabsKeyStore(apiKey: "sk_kept")
        let step = makeStep(keyStore: store)
        await step.refreshSavedKey()
        step.apiKey = "sk_typed"
        try await sync(step)
        XCTAssertEqual(Set(api.keys), ["sk_typed"])
        let kept = try await store.apiKey()
        XCTAssertEqual(kept, "sk_kept", "a typed key doesn't replace the kept one without Remember this key")
    }

    func testATypedKeyIsNotKeptUnlessAskedTo() async throws {
        let store = InMemoryElevenLabsKeyStore()
        let step = makeStep(keyStore: store)
        step.apiKey = "sk_typed"
        try await sync(step)
        guard case .synced = step.syncState else { return XCTFail("\(step.syncState)") }
        let kept = try await store.apiKey()
        XCTAssertNil(kept)
        XCTAssertEqual(step.apiKey, "")
        XCTAssertFalse(step.hasSavedKey)
    }

    func testRememberThisKeyKeepsItOnceTheSyncSucceeds() async throws {
        let store = InMemoryElevenLabsKeyStore()
        let step = makeStep(keyStore: store)
        step.apiKey = "sk_typed"
        step.remembersKey = true
        try await sync(step)
        guard case .synced = step.syncState else { return XCTFail("\(step.syncState)") }
        let kept = try await store.apiKey()
        XCTAssertEqual(kept, "sk_typed")
        XCTAssertTrue(step.hasSavedKey)
        XCTAssertEqual(step.apiKey, "", "the typed copy still goes")
        XCTAssertTrue(step.hasKey, "the next sync can use the kept key")
    }

    func testAFailedSyncKeepsNothingEvenWithRememberOn() async throws {
        api.status = 401
        let store = InMemoryElevenLabsKeyStore()
        let step = makeStep(keyStore: store)
        step.agentIDText = id
        step.apiKey = "sk_mistyped"
        step.remembersKey = true
        step.planSync()
        try await waitFor { if case .failed = step.syncState { true } else { false } }
        let kept = try await store.apiKey()
        XCTAssertNil(kept)
        XCTAssertFalse(step.hasSavedKey)
    }

    func testTheLogSaysWhichKeyWithoutTheKey() async throws {
        let store = InMemoryElevenLabsKeyStore()
        let step = makeStep(keyStore: store)
        step.apiKey = "sk_LOGGED_NEVER_7"
        step.remembersKey = true
        let logStore = VoiceMuxLogger.shared.store
        logStore.clear()
        try await sync(step)
        logStore.flush()
        let log = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains("key=remembered"), log)
        XCTAssertFalse(log.contains("sk_LOGGED_NEVER_7"), log)
        XCTAssertFalse(log.contains(id), log)
    }

    private func waitFor(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line)
        async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }
}

/// An agent with no tools in an empty workspace that records the key of every request, or answers `status`.
private final class KeyRecordingAPI: ElevenLabsToolSync.HTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var _status = 200
    private var _keys: [String] = []
    var status: Int {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    var keys: [String] { lock.withLock { _keys } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let status = lock.withLock {
            _keys.append(request.value(forHTTPHeaderField: "xi-api-key") ?? "")
            return _status
        }
        let body: JSONValue
        switch (request.httpMethod ?? "GET", url.path) {
        case ("GET", "/v1/convai/tools"):
            body = .object(["tools": .array([]), "has_more": .bool(false)])
        case ("GET", _):
            body = .object([
                "name": .string("My agent"),
                "conversation_config": .object(["agent": .object(["prompt": .object(["tool_ids": .array([])])])])
            ])
        case ("POST", _):
            body = .object(["id": .string("tool_1")])
        default:
            body = .object([:])
        }
        return (body.jsonData, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
private final class NoPasteboard: VoiceSetupPasteboard {
    var changeCount: Int { 0 }
    var hasStrings: Bool { false }
    var string: String? { nil }
}
