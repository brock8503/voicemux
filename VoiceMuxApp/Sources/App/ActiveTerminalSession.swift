import Foundation

struct ActiveTerminalSession: Identifiable, Equatable, Sendable {
    /// How many times each automatic source retries before a reconnect draws its first frame. A reconnect still
    /// loading can lose its link again, or be detached by another client; one try would give up for good.
    static let automaticReconnectTriesBeforeFirstFrame = 3
    /// The foreground retry is one per return to the foreground, not one per connection.
    static let foregroundReconnectTriesPerReturn = 1

    let id: SavedWorkspace.ID
    var target: SessionTarget
    var instanceID: UUID
    var runtimeState: TerminalRuntimeState
    /// The automatic retries each source has made since the last drawn first frame.
    private(set) var automaticReconnectTries: [TerminalReconnectSource: Int] = [:]
    var automaticReconnectAttemptedSources: Set<TerminalReconnectSource> { Set(automaticReconnectTries.keys) }

    init(
        target: SessionTarget,
        instanceID: UUID = UUID(),
        runtimeState: TerminalRuntimeState = .connecting
    ) {
        self.id = target.workspace.id
        self.target = target
        self.instanceID = instanceID
        self.runtimeState = runtimeState
    }

    mutating func replaceRuntime(source: TerminalReconnectSource) {
        instanceID = UUID()
        target.opening = source == .restart ? .create : .attach
        reconnectRuntime(source: source)
    }

    /// A reconnect that keeps the runtime, which opens a new connection itself.
    mutating func reconnectRuntime(source: TerminalReconnectSource) {
        runtimeState = .reconnecting(source)
        if !source.isAutomatic {
            automaticReconnectTries.removeAll()
        }
    }

    mutating func applyRuntimeState(_ state: TerminalRuntimeState) {
        runtimeState = state
        if TerminalRuntimeStateProjection.isRootVisibleConnected(state) {
            automaticReconnectTries.removeAll()
        }
    }

    /// A return to the foreground earns a new foreground retry, whatever the last one did.
    mutating func allowForegroundReconnect() {
        automaticReconnectTries[.foreground] = nil
    }

    mutating func markAutomaticReconnectAttempted(source: TerminalReconnectSource) -> Bool {
        guard source.isAutomatic else { return true }
        guard hasAutomaticReconnectTriesLeft(source) else { return false }
        automaticReconnectTries[source, default: 0] += 1
        return true
    }

    func hasAutomaticReconnectTriesLeft(_ source: TerminalReconnectSource) -> Bool {
        let cap = source == .foreground
            ? Self.foregroundReconnectTriesPerReturn
            : Self.automaticReconnectTriesBeforeFirstFrame
        return automaticReconnectTries[source, default: 0] < cap
    }
}

struct TerminalRuntimeAttemptKey: Hashable, Sendable {
    let workspaceID: SavedWorkspace.ID
    let instanceID: UUID

    init(workspaceID: SavedWorkspace.ID, instanceID: UUID) {
        self.workspaceID = workspaceID
        self.instanceID = instanceID
    }

    init(session: ActiveTerminalSession) {
        self.init(workspaceID: session.id, instanceID: session.instanceID)
    }
}

/// Why a runtime attempt stops. Ending the session undoes what VoiceMux left on
/// the server (its zooms); a replacement leaves it for the new attempt, which
/// adopts it from tmux's marks on the server.
enum TerminalRuntimeStopReason: Equatable, Sendable {
    case sessionEnded
    case replacedByNewAttempt
}
