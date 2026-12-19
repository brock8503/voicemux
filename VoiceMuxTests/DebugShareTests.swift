import XCTest
@testable import VoiceMux

/// The per-server "Share debug info" switch, the feed of log lines the debug channel reads, and the default a new
/// session takes.
final class DebugShareTests: XCTestCase {
    func testSavedServerDecodesMissingAsOff() throws {
        let server = SavedServer(displayName: "A", host: "a.example.test", username: "demo")
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(server)) as? [String: Any]
        )
        object.removeValue(forKey: "sharesDebugInfo")
        let old = try JSONSerialization.data(withJSONObject: object)

        XCTAssertFalse(try JSONDecoder().decode(SavedServer.self, from: old).sharesDebugInfo)
    }

    func testSavedServerRoundTrips() throws {
        var server = SavedServer(displayName: "A", host: "a.example.test", username: "demo")
        XCTAssertFalse(server.sharesDebugInfo)
        server.sharesDebugInfo = true
        let data = try JSONEncoder().encode(server)

        XCTAssertTrue(String(bytes: data, encoding: .utf8)?.contains("\"sharesDebugInfo\":true") ?? false)
        XCTAssertEqual(try JSONDecoder().decode(SavedServer.self, from: data), server)
    }

    func testEditingTheServerKeepsTheSwitch() throws {
        var server = SavedServer(displayName: "A", host: "a.example.test", username: "demo")
        server.sharesDebugInfo = true
        let workspace = SavedWorkspace(serverID: server.id, sessionName: "work")
        var draft = TmuxConnectionDraft(server: server, workspace: workspace)
        draft.authenticationKind = .password
        draft.password = "secret"
        XCTAssertTrue(draft.sharesDebugInfo)

        guard case .valid(let validated) = TmuxConnectionDraftValidator.validateServer(
            draft, existingServerID: server.id
        ) else { return XCTFail("the draft didn't validate") }
        XCTAssertTrue(validated.savedServer(identityID: server.identityID).sharesDebugInfo)
    }

    func testFeedDeliversStoredLines() throws {
        let (logger, directory) = makeLogger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lines = LockedLines()
        let id = VoiceMuxLogFeed.shared.subscribe { lines.append($0) }
        defer { VoiceMuxLogFeed.shared.unsubscribe(id) }

        logger.log(.info, .app, "debugShare.feedProbe", ["n": 1])
        logger.store.flush()

        let probe = lines.all.filter { $0.contains("debugShare.feedProbe") }
        XCTAssertEqual(probe.count, 1)
        XCTAssertFalse(probe.first?.hasSuffix("\n") ?? true, "the feed gets the line without its newline")
        XCTAssertTrue(probe.first?.contains("info app debugShare.feedProbe n=1") ?? false, probe.first ?? "")
    }

    func testUnsubscribedFeedGetsNothing() throws {
        let (logger, directory) = makeLogger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let lines = LockedLines()
        let id = VoiceMuxLogFeed.shared.subscribe { lines.append($0) }
        VoiceMuxLogFeed.shared.unsubscribe(id)

        logger.log(.info, .app, "debugShare.feedProbe", ["n": 2])
        logger.store.flush()

        XCTAssertTrue(lines.all.filter { $0.contains("debugShare.feedProbe") }.isEmpty)
    }

    func testSimulatorDefaultOnExceptSimulatedTransport() {
        var server = SavedServer(displayName: "A", host: "a.example.test", username: "demo")
        #if targetEnvironment(simulator)
        XCTAssertTrue(DebugShare.defaultForNewSession(server: server, isSimulatedTransport: false))
        #else
        XCTAssertFalse(DebugShare.defaultForNewSession(server: server, isSimulatedTransport: false))
        #endif
        XCTAssertFalse(DebugShare.defaultForNewSession(server: server, isSimulatedTransport: true))

        server.sharesDebugInfo = true
        XCTAssertTrue(DebugShare.defaultForNewSession(server: server, isSimulatedTransport: false))
        XCTAssertTrue(DebugShare.defaultForNewSession(server: server, isSimulatedTransport: true))
    }

    func testAvailableInDebugBuilds() {
        #if DEBUG
        XCTAssertTrue(DebugShare.isAvailable())
        #endif
    }

    private func makeLogger() -> (VoiceMuxLogger, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugShareTests-\(UUID().uuidString)", isDirectory: true)
        return (VoiceMuxLogger(store: VoiceMuxLogStore(directory: directory)), directory)
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
