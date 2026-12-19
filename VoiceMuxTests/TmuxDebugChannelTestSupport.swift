import Foundation
import XCTest
@testable import VoiceMux

/// A debug channel on fakes: tmux names the client `/dev/pts/3` (key `dev-pts-3`), SFTP is in memory, the feed is
/// pushed by hand and each flush waits for `tick()`.
@MainActor
final class TmuxDebugChannelHarness {
    static let key = "dev-pts-3"
    static let folder = ".cache/voicemux/debug/dev-pts-3"

    struct Refused: Error {}

    let sftpClient = InMemoryVoiceMuxSFTPClient(directories: [])
    private(set) var commands: [String] = []
    private(set) var feedSinks: [UUID: @Sendable (String) -> Void] = [:]
    private(set) var unsubscribedFeeds: [UUID] = []
    private(set) var snapshotCount = 0
    /// How many times the channel logged a failed send.
    private(set) var sendFailureLogs = 0
    var shot = TmuxDebugShot.png(Data([0x89, 0x50, 0x4E, 0x47]))
    /// tmux answers the shot subscription with an error, as tmux before 3.2 does.
    var refusesShotSubscription = false
    let sleeper = TmuxDebugTickSleeper()
    private(set) var channel: TmuxDebugChannel!

    init() {
        let client = sftpClient
        channel = TmuxDebugChannel(
            run: { [weak self] command in
                self?.commands.append(command)
                if self?.refusesShotSubscription == true, command.hasPrefix("refresh-client -B 'voicemux-shot::") {
                    throw TmuxDebugChannelHarness.Refused()
                }
                return command == TmuxClientAnnouncer.clientNameCommand ? "/dev/pts/3\n" : ""
            },
            sftp: { operation in try await operation(client) },
            subscribeFeed: { [weak self] sink in
                let id = UUID()
                self?.feedSinks[id] = sink
                return id
            },
            unsubscribeFeed: { [weak self] id in
                self?.feedSinks[id] = nil
                self?.unsubscribedFeeds.append(id)
            },
            snapshot: { [weak self] in
                guard let self else { return .failed("gone") }
                self.snapshotCount += 1
                return self.shot
            },
            sleep: { [sleeper] duration in try await sleeper.sleep(duration) },
            logSendFailure: { [weak self] _ in self?.sendFailureLogs += 1 }
        )
    }

    /// VoiceMuxLog writing a line, as the feed hands it over.
    func log(_ line: String) {
        for sink in feedSinks.values { sink(line) }
    }

    func turnOnAndAttach() async throws {
        channel.isEnabled = true
        channel.isAttached = true
        try await waitUntil("attached") { self.channel.isActive }
    }

    func exists(_ name: String) async -> Bool {
        await sftpClient.files["\(Self.folder)/\(name)"] != nil
    }

    func text(_ name: String) async -> String? {
        await sftpClient.text(atPath: "\(Self.folder)/\(name)")
    }

    func waitUntil(
        _ what: String,
        timeout: Duration = .seconds(3),
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out waiting until \(what)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// A sleep that returns once per `tick()`, recording what it was asked to wait.
final class TmuxDebugTickSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingTicks = 0
    private var asked: [Duration] = []

    var durations: [Duration] { lock.withLock { asked } }
    var waiting: Int { lock.withLock { waiters.count } }

    func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { continuation in
            lock.withLock {
                asked.append(duration)
                if pendingTicks > 0 {
                    pendingTicks -= 1
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                }
            }
        }
        try Task.checkCancellation()
    }

    func tick() {
        lock.withLock {
            if waiters.isEmpty {
                pendingTicks += 1
            } else {
                waiters.removeFirst().resume()
            }
        }
    }
}
