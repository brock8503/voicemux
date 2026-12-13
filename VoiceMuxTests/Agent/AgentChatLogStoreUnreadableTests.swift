import XCTest
@testable import VoiceMux

/// The chat history when its files are there but can't be read, as before the phone's first unlock: nothing is
/// removed and the index isn't overwritten, so the history is whole once they can be read again.
@MainActor final class AgentChatLogStoreUnreadableTests: XCTestCase {
    private var directory: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store() -> AgentChatLogStore {
        AgentChatLogStore(directory: directory, now: { [now] in now }, retention: { .days90 })
    }

    private func conversation() -> AgentChatLogConversation {
        let id = UUID()
        let turn = AgentHistoryTurn(id: "\(id):0", kind: .user, text: "deploy the api", time: now)
        return AgentChatLogConversation(
            AgentHistoryConversation(id: id, startedAt: now.addingTimeInterval(-60), server: "mac", session: "main",
                                     turns: [turn]),
            window: "editor",
            endedAt: now
        )
    }

    private func setReadable(_ readable: Bool, _ urls: [URL]) throws {
        for url in urls {
            try FileManager.default.setAttributes([.posixPermissions: readable ? 0o644 : 0o000], ofItemAtPath: url.path)
        }
    }

    func testATrimWhileNothingCanBeReadRemovesNoConversation() throws {
        let store = store()
        let saved = [conversation(), conversation()]
        saved.forEach(store.append)
        let files = [store.indexURL] + saved.map { store.conversationURL($0.id) }
        try setReadable(false, files)

        store.trim()

        try setReadable(true, files)
        XCTAssertEqual(store.entries().map(\.id), saved.map(\.id))
        XCTAssertNotNil(store.conversation(saved[0].id))
    }

    func testSavingWhileTheIndexCantBeReadLeavesTheIndexWhole() throws {
        let store = store()
        let saved = conversation()
        store.append(saved)
        try setReadable(false, [store.indexURL])

        store.append(conversation())

        try setReadable(true, [store.indexURL])
        XCTAssertEqual(store.entries().map(\.id), [saved.id])
    }
}
