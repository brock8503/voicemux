#if DEBUG
import Foundation

/// UI tests start with an empty chat history and its settings at their defaults; with
/// `VOICEMUX_UI_TEST_CHAT_LOG=seed` it holds three conversations: one today in session "main" window "editor" with a
/// tool step that ran and one that failed, one yesterday on Home, and one ten days ago in "ops" > "logs".
enum AgentChatLogUITestFixture {
    static func prepare(
        _ store: AgentChatLogStore,
        environment: [String: String] = VoiceMuxProcessEnvironment.current,
        defaults: UserDefaults = .standard,
        now: Date = Date()
    ) {
        guard environment["VOICEMUX_UI_TESTING"] == "1" else { return }
        store.clear()
        defaults.removeObject(forKey: AgentChatLogSettings.isOnKey)
        defaults.removeObject(forKey: AgentChatLogSettings.retentionKey)
        guard environment["VOICEMUX_UI_TEST_CHAT_LOG"] == "seed" else { return }
        let day: TimeInterval = 24 * 60 * 60
        let calendar = Calendar.current
        let todayNoon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let today = min(todayNoon, now.addingTimeInterval(-60))
        store.append(conversation(
            "seed-today", at: today, session: "main", window: "editor",
            turns: [
                Turn(.user, "Rename the build window and run the tests", nil, []),
                Turn(.tool, "rename_window", "done", ["window build"]),
                Turn(.tool, "run_command", "failed", ["pane %3"]),
                Turn(.agent, "Renamed it. The test run failed to start in pane %3.", nil, [])
            ]
        ))
        store.append(conversation(
            "seed-yesterday", at: today.addingTimeInterval(-day), session: nil, window: nil,
            turns: [Turn(.user, "What's using the CPU?", nil, []), Turn(.agent, "Nothing heavy right now.", nil, [])]
        ))
        store.append(conversation(
            "seed-older", at: today.addingTimeInterval(-10 * day), session: "ops", window: "logs",
            turns: [Turn(.user, "Tail the deploy log", nil, []), Turn(.agent, "Following it in pane %1.", nil, [])]
        ))
    }

    private struct Turn {
        let kind: AgentHistoryTurn.Kind
        let text: String
        let outcome: String?
        let targets: [String]

        init(_ kind: AgentHistoryTurn.Kind, _ text: String, _ outcome: String?, _ targets: [String]) {
            (self.kind, self.text, self.outcome, self.targets) = (kind, text, outcome, targets)
        }
    }

    private static func conversation(
        _ name: String,
        at time: Date,
        session: String?,
        window: String?,
        turns: [Turn]
    ) -> AgentChatLogConversation {
        let id = UUID()
        let kept = turns.enumerated().map { index, turn in
            AgentHistoryTurn(
                id: "\(name)-\(index)", kind: turn.kind, text: turn.text, targets: turn.targets, outcome: turn.outcome,
                time: time.addingTimeInterval(Double(index))
            )
        }
        return AgentChatLogConversation(
            AgentHistoryConversation(
                id: id, startedAt: time, server: session == nil ? nil : "mac-mini", session: session, turns: kept
            ),
            window: window,
            endedAt: time.addingTimeInterval(60)
        )
    }
}
#endif
