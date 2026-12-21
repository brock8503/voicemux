#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// What the simulated tmux server keeps across connections and clients.
/// The sessions made and killed on the simulated server after the attach (`SimulatedTmuxServer.lateSession`,
/// `new-session` and `kill-session`), which the UI tests' session listing applies to the ones it was given.
final class SimulatedSessionChanges: @unchecked Sendable {
    static let shared = SimulatedSessionChanges()
    private let lock = NSLock()
    private var made: [String] = []
    private var killed: Set<String> = []

    func make(_ name: String) { lock.withLock { made.append(name); killed.remove(name) } }
    func kill(_ name: String) { lock.withLock { _ = killed.insert(name) } }
    func resetForInProcessTests() { lock.withLock { made = []; killed = [] } }

    /// `names` and the sessions made since, less those killed.
    func applied(to names: [String]) -> [String] {
        lock.withLock { (names + made.filter { !names.contains($0) }).filter { !killed.contains($0) } }
    }
}

/// Commands the simulated server's shells ran after the attach (`SimulatedTmuxServer.historyBump`), which the UI
/// tests' history reader lists after the ones it was given.
final class SimulatedShellHistoryLog: @unchecked Sendable {
    static let shared = SimulatedShellHistoryLog()
    private let lock = NSLock()
    private var commands: [String] = []

    func append(_ command: String) { lock.withLock { commands.append(command) } }
    var all: [String] { lock.withLock { commands } }

    /// Forgets what the shells ran, for an in-process test's next launch (XCUITest gets a new process).
    func resetForInProcessTests() { lock.withLock { commands = [] } }
}

/// What a tmux server holds for all its clients: its global environment and server options. Two simulated clients
/// given one store see each other's.
final class SimulatedTmuxServerStore: @unchecked Sendable {
    private let lock = NSLock()
    private var environment: [String: String] = [:]
    private var serverOptions: [String: String] = [:]

    func setEnvironment(_ name: String, _ value: String) { lock.withLock { environment[name] = value } }
    func environment(_ name: String) -> String? { lock.withLock { environment[name] } }
    func setServerOption(_ name: String, _ value: String?) { lock.withLock { serverOptions[name] = value } }
    var allServerOptions: [String: String] { lock.withLock { serverOptions } }

    private var identityQueries = 0
    /// How many times a client asked which server and session it is on (`TmuxServerIdentity.queryCommand`).
    var identityQueryCount: Int { lock.withLock { identityQueries } }
    func countIdentityQuery() { lock.withLock { identityQueries += 1 } }
}
#endif
