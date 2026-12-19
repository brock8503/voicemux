import Foundation

/// What the app gives for a `voicemux-shot` request: its window as a PNG, or why it couldn't.
enum TmuxDebugShot: Equatable, Sendable {
    case png(Data)
    case failed(String)

    static let backgroundedReason = "app in background"
    static let noWindowReason = "no window"
    static let nothingDrawnReason = "nothing drawn"
    static let sharingOffReason = "debug sharing off"

    /// The shot of `window`, drawn by `draw`, unless the app is away or has no window to draw. A backgrounded app
    /// never draws, so a request never gets a black picture.
    @MainActor static func take<Window>(
        isAppActive: Bool,
        window: Window?,
        draw: (Window) -> Data?
    ) -> TmuxDebugShot {
        guard isAppActive else { return .failed(backgroundedReason) }
        guard let window else { return .failed(noWindowReason) }
        guard let data = draw(window), !data.isEmpty else { return .failed(nothingDrawnReason) }
        return .png(data)
    }
}

/// Where the debug stream writes on the server, relative to the SFTP home, and what it asks tmux.
enum TmuxDebugPaths {
    static let subscriptionName = "voicemux-shot"
    static let unsubscribeCommand = "refresh-client -B '\(subscriptionName)'"
    static let rotationBytes: Int64 = 5_000_000
    static let parents = [".cache", ".cache/voicemux", ".cache/voicemux/debug"]

    /// The client's key: its `@voicemux-client-` option name without the prefix, as `voicemux-clients` lists it.
    static func clientKey(forClient client: String) -> String? {
        TmuxClientAnnouncer.optionName(forClient: client)
            .map { String($0.dropFirst(TmuxClientAnnouncer.optionPrefix.count)) }
    }

    static func shotOption(key: String) -> String { "@voicemux-shot-\(key)" }

    static func subscribeCommand(key: String) -> String {
        "refresh-client -B '\(subscriptionName)::#{\(shotOption(key: key))}'"
    }

    static func folder(key: String) -> String { ".cache/voicemux/debug/\(key)" }
    static func shots(key: String) -> String { "\(folder(key: key))/shots" }
    static func log(key: String) -> String { "\(folder(key: key))/app.log" }
    static func previousLog(key: String) -> String { "\(folder(key: key))/app.log.1" }

    /// The directories a client's files need, outermost first.
    static func directories(key: String) -> [String] {
        parents + [folder(key: key), shots(key: key)]
    }

    /// The request id in a subscription value, when it is one `voicemux-shot` makes: `YYYYmmdd-HHMMSS-<4 hex>`.
    /// Anything else is ignored, so a value never names a path of its own.
    static func requestID(fromValue value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = Array(id.unicodeScalars)
        guard scalars.count == 20, scalars[8] == "-", scalars[15] == "-" else { return nil }
        let digits = scalars[0..<8] + scalars[9..<15]
        let hex = scalars[16..<20]
        guard digits.allSatisfy({ ("0"..."9").contains($0) }),
              hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        else { return nil }
        return id
    }
}

/// The lines VoiceMuxLog hands the debug stream, from its own queue, held for the main actor to send.
final class TmuxDebugLineInbox: @unchecked Sendable {
    /// Lines that report the stream's own failed sends; sending them would only feed its failures back to it.
    static let ownFailureEvent: StaticString = "debugStream.sendFailed"

    private let lock = NSLock()
    private var buffer: TmuxDebugLogBuffer

    init(buffer: TmuxDebugLogBuffer = TmuxDebugLogBuffer()) {
        self.buffer = buffer
    }

    func add(_ line: String) {
        guard !line.contains(Self.ownFailureEvent.description) else { return }
        lock.withLock { buffer.add(line) }
    }

    func takeBatch() -> String? {
        lock.withLock { buffer.takeBatch() }
    }

    func putBack(_ batch: String) {
        lock.withLock { buffer.putBack(batch) }
    }

    func removeAll() {
        lock.withLock { buffer.removeAll() }
    }
}
