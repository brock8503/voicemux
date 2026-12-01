import UIKit
import XCTest
@testable import VoiceMux

final class VoiceMuxReconnectLogTests: XCTestCase {
    func testKeepsTheLastEventsOldestFirst() {
        let log = VoiceMuxReconnectLog(capacity: 3)
        for index in 1...5 { log.record("e\(index)") }

        XCTAssertEqual(log.entries.map(\.event), ["e3", "e4", "e5"])
    }

    func testBelowCapacityKeepsEverything() {
        let log = VoiceMuxReconnectLog(capacity: 100)
        log.record("a")
        log.record("b")

        XCTAssertEqual(log.entries.map(\.event), ["a", "b"])
    }

    func testFormatsOneTimestampedLinePerEvent() {
        let log = VoiceMuxReconnectLog(capacity: 10, now: { Date(timeIntervalSince1970: 0) })
        log.record("reconnect.begin", [("session", "ABCD1234"), ("source", "foreground")])

        XCTAssertEqual(
            log.formatted(),
            "VoiceMux reconnect log (1 events)\n1970-01-01T00:00:00.000Z reconnect.begin session=ABCD1234 source=foreground"
        )
    }

    func testRecordsFromManyThreads() {
        let log = VoiceMuxReconnectLog(capacity: 100)
        DispatchQueue.concurrentPerform(iterations: 1000) { log.record("e\($0)") }

        XCTAssertEqual(log.entries.count, 100)
    }

    @MainActor
    func testAFreezeWithNoTerminalAreaSaysWhy() {
        XCTAssertEqual(GhosttyReconnectCarryover().freeze(), .noAnchor)
    }

    /// The root's reconnect writes what it decided and kept, and the failure that drops the screen, and never the
    /// server's name or the failure's own words.
    @MainActor
    func testTheRootLogsAReconnectWithoutNamingTheServer() async throws {
        let log = VoiceMuxReconnectLog()
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let a = SavedWorkspace(serverID: server.id, sessionName: "secret-session")
        let harness = makeRootModelHarness(servers: [server], workspaces: [a], reconnectLog: log)
        try await harness.credentialHelper.savePassword("secret", for: server.id)
        await harness.model.load()
        await harness.model.connect(to: a.id)
        let instanceID = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: a.id, instanceID: instanceID, state: .connected, source: .readiness
        ))
        harness.model.reconnectCarryover(for: a.id).keep(UIView())

        harness.model.handleAppLifecyclePhase(.background)
        let current = try XCTUnwrap(harness.model.activeSessions.first?.instanceID)
        _ = harness.model.handleTerminalRuntimeStateUpdate(TerminalRuntimeStateUpdate(
            workspaceID: a.id, instanceID: current,
            state: .disconnected(TerminalDisconnectReason(kind: .transportIO, message: "build.example.test closed")),
            source: .runtime
        ))

        let text = log.formatted()
        XCTAssertTrue(text.contains("phase phase=background"), text)
        XCTAssertTrue(text.contains("outcome=reconnect_started_transport_loss"), text)
        XCTAssertTrue(text.contains("reconnect.begin"), text)
        XCTAssertTrue(text.contains("lastScreen"), text)
        XCTAssertTrue(text.contains("decision=keep kept=snapshot"), text)
        for secret in ["build.example.test", "Build Host", "builder", "secret-session", "closed"] {
            XCTAssertFalse(text.contains(secret), "\(secret) in \(text)")
        }
    }
}
