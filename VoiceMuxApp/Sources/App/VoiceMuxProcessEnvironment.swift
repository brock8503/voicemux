import Foundation

/// The process environment, plus, in DEBUG and live UI testing builds, VoiceMux's own settings passed as launch
/// arguments (`-VOICEMUX_UI_TESTING 1`): some cloud simulators, such as Appetize, pass launch arguments to an iOS app
/// but not environment variables. Only `VOICEMUX_` settings come from arguments, and the environment wins when both
/// give one, so XCUITest's launch environment behaves as before. Release builds read the environment alone.
enum VoiceMuxProcessEnvironment {
    #if DEBUG
    /// Read once, until an in-process test changes the process environment and calls
    /// `reloadForInProcessTests`.
    static var current: [String: String] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached { return cached }
        let process = ProcessInfo.processInfo
        let value = merging(environment: process.environment, arguments: process.arguments)
        cached = value
        return value
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cached: [String: String]?

    /// Drops the read environment, so the next read sees what an in-process test set with setenv.
    static func reloadForInProcessTests() {
        cacheLock.lock()
        cached = nil
        cacheLock.unlock()
    }
    #else
    static let current: [String: String] = {
        let environment = ProcessInfo.processInfo.environment
        #if VOICEMUX_LIVE_UI_TESTING
        return merging(environment: environment, arguments: ProcessInfo.processInfo.arguments)
        #else
        return environment
        #endif
    }()
    #endif

    /// `environment` with each `-VOICEMUX_<NAME> <value>` pair in `arguments` added, unless the environment has it.
    static func merging(environment: [String: String], arguments: [String]) -> [String: String] {
        var merged = environment
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            let next = arguments.index(after: index)
            if argument.hasPrefix("-VOICEMUX_"), next < arguments.endIndex {
                let key = String(argument.dropFirst())
                if merged[key] == nil { merged[key] = arguments[next] }
                index = arguments.index(after: next)
            } else {
                index = next
            }
        }
        return merged
    }
}
