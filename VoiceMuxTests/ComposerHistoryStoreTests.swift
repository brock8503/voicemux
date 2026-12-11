@testable import VoiceMux
import XCTest

@MainActor
final class ComposerHistoryStoreTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ComposerHistoryStoreTests-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "ComposerHistoryStoreTests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func makeStore() -> ComposerHistoryStore {
        ComposerHistoryStore(directory: directory, defaults: defaults, now: { Date(timeIntervalSince1970: 1_796_400_000) })
    }

    /// Kept before the send, so a send that never comes back still leaves the message; the outcome follows.
    func testAMessageIsKeptBeforeItsSendAndGetsItsOutcome() {
        let store = makeStore()
        let id = store.recordBeforeSend("git status", target: .terminal(label: "main: api"))
        XCTAssertEqual(store.entries.map(\.outcome), [.pending])

        XCTAssertEqual(makeStore().entries.map(\.text), ["git status"], "it wasn't on disk before the send")
        XCTAssertEqual(store.entries.map(\.outcome), [.pending], "this launch's own entry stays pending")

        store.setOutcome(.failed, for: id)
        let reloaded = makeStore().entries
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded[0].outcome, .failed)
        XCTAssertEqual(reloaded[0].target, .terminal(label: "main: api"))
        XCTAssertEqual(reloaded[0].date, Date(timeIntervalSince1970: 1_796_400_000))
    }

    /// A send still pending when the app stopped never finished, so it reads as failed next launch.
    func testAPendingEntryFromAnEarlierLaunchReadsAsFailed() {
        _ = makeStore().recordBeforeSend("interrupted", target: .agent)
        XCTAssertEqual(makeStore().entries.map(\.outcome), [.failed])
    }

    func testEmptyMessagesAndSavingOffKeepNothing() {
        let store = makeStore()
        XCTAssertNil(store.recordBeforeSend("  \n", target: .agent))
        store.isSaving = false
        XCTAssertNil(store.recordBeforeSend("hello", target: .agent))
        XCTAssertEqual(store.entries, [])
        store.setOutcome(.sent, for: nil)

        store.isSaving = true
        XCTAssertNotNil(store.recordBeforeSend("hello", target: .agent))
        XCTAssertEqual(store.entries.count, 1)
    }

    func testSavingIsOnByDefault() {
        XCTAssertTrue(makeStore().isSaving)
    }

    func testTheOldestGoPastFiveHundredEntries() {
        let store = makeStore()
        for index in 0..<505 { _ = store.recordBeforeSend("message \(index)", target: .agent) }
        XCTAssertEqual(store.entries.count, ComposerHistoryStore.maxEntries)
        XCTAssertEqual(store.entries.first?.text, "message 5")
        XCTAssertEqual(store.entries.last?.text, "message 504")
    }

    func testTheOldestGoPastTwoMegabytesButTheNewestStays() {
        let store = makeStore()
        let big = String(repeating: "x", count: 900 * 1024)
        for _ in 0..<3 { _ = store.recordBeforeSend(big, target: .agent) }
        XCTAssertEqual(store.entries.count, 2, "three 900 KB messages are over 2 MB")
        let huge = String(repeating: "y", count: 3 * 1024 * 1024)
        _ = store.recordBeforeSend(huge, target: .agent)
        XCTAssertEqual(store.entries.map(\.text), [huge], "the newest is kept however long")
    }

    func testDeleteAndClearAll() throws {
        let store = makeStore()
        let first = store.recordBeforeSend("one", target: .agent)
        _ = store.recordBeforeSend("two", target: .agent)
        store.delete(try XCTUnwrap(first))
        XCTAssertEqual(makeStore().entries.map(\.text), ["two"])
        store.clearAll()
        XCTAssertEqual(makeStore().entries, [])
    }

    /// The file is unreadable while the device is locked, and it isn't where Export Logs looks. The simulator
    /// doesn't apply file protection, so there only the write's options are checked.
    func testTheFileHasCompleteProtectionAndIsOutsideTheLogs() throws {
        XCTAssertTrue(ComposerHistoryStore.writeOptions.contains(.completeFileProtection))
        let store = makeStore()
        _ = store.recordBeforeSend("secret plan", target: .agent)
#if !targetEnvironment(simulator)
        let file = directory.appendingPathComponent("history.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.protectionKey] as? FileProtectionType, .complete)
#endif
        XCTAssertFalse(ComposerHistoryStore.defaultDirectory.path.hasPrefix(VoiceMuxLogStore.defaultDirectory.path))
    }

    /// The text never reaches the log, even when saving fails.
    func testTheTextIsNeverLogged() throws {
        let logStore = VoiceMuxLogger.shared.store
        logStore.clear()
        // A file where the directory should be makes every save fail.
        try Data().write(to: directory)
        let store = makeStore()
        _ = store.recordBeforeSend("do not log this text", target: .agent)
        logStore.flush()
        let log = logStore.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertTrue(log.contains("composerHistory.saveFailed"), log)
        XCTAssertFalse(log.contains("do not log this text"), log)
    }
}

/// What the Settings section shows of the history.
@MainActor
final class ComposerHistoryViewTests: XCTestCase {
    private func entry(_ text: String, _ date: Date, _ target: ComposerHistoryTarget = .agent) -> ComposerHistoryEntry {
        ComposerHistoryEntry(id: UUID(), text: text, date: date, target: target, outcome: .sent, dictated: nil)
    }

    func testDaysAreNewestFirstUnderTodayYesterdayAndTheDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_400_000)
        let entries = [
            entry("older", now.addingTimeInterval(-3 * 86_400)),
            entry("yesterday", now.addingTimeInterval(-86_400)),
            entry("today 1", now.addingTimeInterval(-60)),
            entry("today 2", now),
        ]
        let days = ComposerHistoryView.days(entries, now: now, calendar: calendar)
        XCTAssertEqual(days.map(\.title).prefix(2), ["Today", "Yesterday"])
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].entries.map(\.text), ["today 2", "today 1"])
        XCTAssertEqual(days[2].entries.map(\.text), ["older"])
    }

    func testTheRowsBreadcrumbAndBadge() {
        XCTAssertEqual(ComposerHistoryTarget.terminal(label: "init: voicemux", path: ["init", "voicemux", "claude"]).breadcrumb,
                       "init › voicemux › claude")
        XCTAssertEqual(ComposerHistoryTarget.terminal(label: "init: voicemux").breadcrumb, "init: voicemux")
        XCTAssertEqual(ComposerHistoryTarget.agent.breadcrumb, "Agent")
        XCTAssertEqual(ComposerHistoryView.outcomeLabel(.sent), "Sent")
        XCTAssertEqual(ComposerHistoryView.outcomeLabel(.failed), "Failed to send")
        XCTAssertEqual(ComposerHistoryView.outcomeLabel(.rejected), "Failed to send")
        XCTAssertEqual(ComposerHistoryView.footnote, "Kept on this iPhone only, last 500 messages. Never logged or exported.")
    }

    /// Entries saved before dictation and the full path were kept still read.
    func testOlderEntriesStillDecode() throws {
        let json = #"[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","text":"ls","date":0,"target":{"terminal":{"label":"main"}},"outcome":"sent"}]"#
        let entries = try JSONDecoder().decode([ComposerHistoryEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.first?.target, .terminal(label: "main"))
        XCTAssertEqual(entries.first?.isDictated, false)
    }

    /// Dictation in the draft is kept with the message.
    func testADictatedDraftIsKeptAsDictated() async {
        let recorder = ComposerHistoryRecorder()
        let session = AgentSession(transportFactory: { throw AgentConfigurationError.missingAgent }, contextProvider: { [:] },
                                   composerHistory: recorder)
        await session.sendStartingConversation("said aloud", dictated: true)
        XCTAssertEqual(recorder.dictated, [true])
    }
}

/// Records in memory, for the composers' tests.
@MainActor final class ComposerHistoryRecorder: ComposerHistoryRecording {
    struct Recorded: Equatable {
        let text: String
        let target: ComposerHistoryTarget
        var outcome: ComposerHistoryOutcome
    }

    private(set) var recorded: [UUID: Recorded] = [:]
    private(set) var dictated: [Bool] = []
    private var order: [UUID] = []

    var all: [Recorded] { order.compactMap { recorded[$0] } }

    func recordBeforeSend(_ text: String, target: ComposerHistoryTarget, dictated: Bool) -> UUID? {
        self.dictated.append(dictated)
        let id = UUID()
        recorded[id] = Recorded(text: text, target: target, outcome: .pending)
        order.append(id)
        return id
    }

    func setOutcome(_ outcome: ComposerHistoryOutcome, for id: UUID?) {
        guard let id else { return }
        recorded[id]?.outcome = outcome
    }
}

/// Both composers keep each message before its send and give it the send's outcome.
@MainActor
final class ComposerHistoryCaptureTests: XCTestCase {
    private func destination(
        label: String? = "main: api", paste: Bool, enter: Bool = true, onPaste: @escaping () -> Void = {}
    ) -> GhosttyComposerSubmissionDestination {
        GhosttyComposerSubmissionDestination(
            workspaceID: UUID(), surfaceID: UUID(), destinationLabel: label,
            makeAttachmentTransferService: { FailingComposerAttachmentTransferService() },
            prepareTerminalInput: {},
            sendPaste: { _ in onPaste(); return paste },
            sendEnter: { enter }
        )
    }

    private func waitForOutcome(_ recorder: ComposerHistoryRecorder) async {
        for _ in 0..<200 where recorder.all.first?.outcome == .pending {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testTheTerminalComposerKeepsAMessageBeforeThePasteAndMarksItSent() async {
        let recorder = ComposerHistoryRecorder()
        let composer = GhosttyComposerModel(history: recorder)
        composer.draft = "make test"
        var pendingAtPaste: [ComposerHistoryRecorder.Recorded] = []
        composer.submit(to: destination(paste: true, onPaste: { pendingAtPaste = recorder.all }))
        await waitForOutcome(recorder)
        XCTAssertEqual(pendingAtPaste, [.init(text: "make test", target: .terminal(label: "main: api"), outcome: .pending)])
        XCTAssertEqual(recorder.all.map(\.outcome), [.sent])
    }

    func testARefusedPasteIsRejectedAndAnUnfinishedSendFailed() async {
        let rejected = ComposerHistoryRecorder()
        let composer = GhosttyComposerModel(history: rejected)
        composer.draft = "ls"
        composer.submit(to: destination(paste: false))
        await waitForOutcome(rejected)
        XCTAssertEqual(rejected.all.map(\.outcome), [.rejected])

        let failed = ComposerHistoryRecorder()
        let other = GhosttyComposerModel(history: failed)
        other.draft = "ls"
        other.submit(to: destination(paste: true, enter: false))
        await waitForOutcome(failed)
        XCTAssertEqual(failed.all.map(\.outcome), [.failed])
    }

    func testTheDrawerKeepsAMessageAndMarksItSentOnceLive() async {
        let recorder = ComposerHistoryRecorder()
        let transport = ScriptedAgentTransport(script: AgentScript(steps: [
            AgentScript.Step(on: .start, emit: [.phase(.connecting), .delay(milliseconds: 100), .phase(.live)]),
        ]))
        let session = AgentSession(transportFactory: { transport }, contextProvider: { [:] }, composerHistory: recorder)
        session.presentation = .expanded
        await session.sendStartingConversation("hello")
        let sent = await agentWaitUntil { recorder.all.map(\.outcome) == [.sent] }
        XCTAssertTrue(sent, "\(recorder.all)")
        XCTAssertEqual(recorder.all.first?.target, .agent)
    }

    /// With no agent set up the message can't go: rejected, and the draft keeps it.
    func testTheDrawerMarksAMessageRejectedWithoutAnAgent() async {
        let recorder = ComposerHistoryRecorder()
        let session = AgentSession(
            transportFactory: { throw AgentConfigurationError.missingAgent }, contextProvider: { [:] },
            composerHistory: recorder
        )
        session.presentation = .expanded
        await session.sendStartingConversation("hello")
        XCTAssertEqual(recorder.all, [.init(text: "hello", target: .agent, outcome: .rejected)])
        XCTAssertEqual(session.composerDraft, "hello")
    }
}
