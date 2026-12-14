import SwiftUI
import XCTest
@testable import VoiceMux

/// Settings' "Remember conversations" switch and "Clear Agent Memory" button.
@MainActor final class AgentMemorySettingsTests: XCTestCase {
    func testTheRowsDraw() {
        let host = UIHostingController(rootView: List { AgentMemorySettingsRows() })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        XCTAssertGreaterThan(host.view.bounds.height, 0)
        window.isHidden = true
    }

    func testRememberingIsOnUntilTurnedOff() throws {
        let suite = "AgentMemorySettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(AgentHistoryKeeper.isEnabled(in: defaults))
        defaults.set(false, forKey: AgentHistoryKeeper.isEnabledKey)
        XCTAssertFalse(AgentHistoryKeeper.isEnabled(in: defaults))
    }

    /// The button wipes the agent's memory, not the user's chat history in Conversations, and says so.
    func testTheClearButtonNamesTheAgentsMemoryNotTheChatHistory() {
        XCTAssertEqual(AgentMemorySettingsRows.clearTitle, "Clear Agent Memory")
        XCTAssertEqual(AgentMemorySettingsRows.clearConfirm, "Clear Memory")
        XCTAssertTrue(AgentMemorySettingsRows.clearMessage.contains("the agent's memory"))
        for text in [AgentMemorySettingsRows.clearTitle, AgentMemorySettingsRows.clearConfirm,
                     AgentMemorySettingsRows.clearMessage] {
            XCTAssertFalse(text.localizedCaseInsensitiveContains("conversation history"), text)
            XCTAssertNotEqual(text, AgentChatLogView.clearTitle, "the memory and the chat log share a name")
        }
    }

    func testClearingDeletesTheHistory() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AgentHistoryStore(directory: directory)
        store.append(AgentHistoryConversation(
            id: UUID(), startedAt: Date(), server: nil, session: nil,
            turns: [AgentHistoryTurn(id: "1", kind: .user, text: "hello", time: Date())]
        ))
        AgentMemorySettingsRows(store: store).clear()
        XCTAssertTrue(store.load().isEmpty)
    }
}
