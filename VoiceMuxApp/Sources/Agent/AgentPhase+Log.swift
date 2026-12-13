extension AgentPhase {
    /// The phase's case alone, for the log: a failure's message can be the SDK's or the server's words, which may
    /// echo a key or a host, and an end's reason the server's.
    var logName: String {
        switch self {
        case .idle: "idle"
        case .connecting: "connecting"
        case .live: "live"
        case .ended(let reason): reason == nil ? "ended" : "ended(reason)"
        case .failed: "failed"
        }
    }
}
