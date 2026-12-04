import Foundation
import NIOCore

extension VoiceMuxLog {
    /// A close that failed. Closing a channel that is already closed is part of a normal teardown (the server or
    /// an earlier close got there first), so it is logged at debug; any other failure stays a warning.
    static func closeFailed(
        _ category: VoiceMuxLogCategory,
        _ event: StaticString,
        _ fields: KeyValuePairs<String, Any> = [:],
        error: any Error
    ) {
        log(
            isAlreadyClosed(error) ? .debug : .warning, category, event,
            pairs: fields.map { ($0.key, "\($0.value)") }, error: error
        )
    }

    /// Whether `error`, or an error under it, is NIO's `alreadyClosed`.
    static func isAlreadyClosed(_ error: any Error) -> Bool {
        var current: (any Error)? = error
        var depth = 0
        while let error = current, depth < 4 {
            if case .alreadyClosed? = error as? ChannelError { return true }
            current = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error
            depth += 1
        }
        return false
    }
}
