import SwiftUI

/// The chat history as Settings shows it: the saved conversations' entries, read from `store` when a page appears.
@MainActor final class AgentChatLog: ObservableObject {
    static let shared: AgentChatLog = {
        #if DEBUG
        AgentChatLogUITestFixture.prepare(.shared)
        #endif
        return AgentChatLog(store: .shared)
    }()

    let store: AgentChatLogStore
    @Published private(set) var entries: [AgentChatLogEntry] = []

    init(store: AgentChatLogStore) {
        self.store = store
    }

    func reload() {
        entries = store.entries()
    }

    /// Removes what is past Keep, as when Keep is shortened.
    func trim() {
        store.trim()
        reload()
    }

    func clear() {
        store.clear()
        reload()
    }
}

/// Settings > Agent > Conversations: "Save chat history", how long to keep it, the saved conversations by day,
/// newest first, and Clear Conversations.
struct AgentChatLogView: View {
    static let footnote = "Kept on this iPhone only. The agent doesn't read it."
    static let emptyText = "Conversations with the agent show here once they end."
    static let offText = "Chat history is off."
    static let clearTitle = "Clear Conversations"
    static let clearConfirm = "Clear All"
    static let clearMessage =
        "This deletes every saved conversation from this iPhone. The agent's memory isn't changed."

    @ObservedObject var log: AgentChatLog
    @AppStorage(AgentChatLogSettings.isOnKey) private var isOn = true
    @AppStorage(AgentChatLogSettings.retentionKey) private var retention = AgentChatLogRetention.default
    @State private var isConfirmingClear = false

    var body: some View {
        Form {
            Section {
                Toggle("Save chat history", isOn: $isOn)
                    .font(VoiceMuxFont.body)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("agent.chatlog.saving")
                VoiceMuxMenuPicker(title: "Keep", selection: $retention, valueTitle: retention.title) {
                    ForEach(AgentChatLogRetention.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .font(VoiceMuxFont.body)
                .accessibilityIdentifier("agent.chatlog.retention")
            } footer: {
                Text(Self.footnote)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            if log.entries.isEmpty {
                Section {
                    Text(isOn ? Self.emptyText : Self.offText)
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityIdentifier("agent.chatlog.empty")
                }
                .homeListRowSurface()
            } else {
                ForEach(Self.days(log.entries), id: \.start) { day in
                    Section(voiceMuxHeader: day.title) {
                        ForEach(day.entries) { entry in
                            NavigationLink {
                                AgentChatLogTranscriptView(entry: entry, store: log.store)
                            } label: {
                                AgentChatLogRow(entry: entry)
                            }
                        }
                    }
                    .homeListRowSurface()
                }
                Section {
                    Button(Self.clearTitle + "…", role: .destructive) { isConfirmingClear = true }
                        .font(VoiceMuxFont.body)
                        .accessibilityIdentifier("agent.chatlog.clear")
                }
                .homeListRowSurface()
            }
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle("Conversations")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(Self.clearTitle + "?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button(Self.clearConfirm, role: .destructive) { log.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.clearMessage)
        }
        .onAppear { log.reload() }
        .onChange(of: retention) { _, _ in log.trim() }
    }

    struct Day {
        /// The day's first moment, so days with the same title in different years stay apart.
        let start: Date
        let title: String
        let entries: [AgentChatLogEntry]
    }

    /// Newest first, grouped by the day each started: "Today", "Yesterday", then the date, with its year when that
    /// isn't this year.
    static func days(_ entries: [AgentChatLogEntry], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        var days: [Day] = []
        for entry in entries.sorted(by: { $0.startedAt > $1.startedAt }) {
            let start = calendar.startOfDay(for: entry.startedAt)
            if let last = days.last, last.start == start {
                days[days.count - 1] = Day(start: start, title: last.title, entries: last.entries + [entry])
            } else {
                days.append(Day(start: start, title: title(of: entry.startedAt, now: now, calendar: calendar),
                                entries: [entry]))
            }
        }
        return days
    }

    private static func title(of date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let day = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(day) : date.formatted(day.year())
    }
}

/// A saved conversation in the list: its first line, then when and where it started. The place wraps rather than
/// truncating, at every text size; the first line takes two lines, or all it needs at the accessibility sizes.
struct AgentChatLogRow: View {
    let entry: AgentChatLogEntry
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.firstLine)
                .font(VoiceMuxFont.body)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .foregroundStyle(.primary)
            Text(entry.startedAt.formatted(date: .omitted, time: .shortened) + " · " + entry.place)
                .font(VoiceMuxFont.font(.caption))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(
            entry.firstLine + ", " + entry.startedAt.formatted(date: .omitted, time: .shortened) + ", " + entry.place
        ))
        .accessibilityIdentifier("agent.chatlog.row.\(entry.id.uuidString)")
    }
}

extension AgentChatLogEntry {
    /// Where it started: "session > window", the session alone without a window, or Home.
    var place: String {
        guard let session else { return "Home" }
        return window.map { "\(session) > \($0)" } ?? session
    }
}
